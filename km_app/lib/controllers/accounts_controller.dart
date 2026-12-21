/// Account list state: the shared token file and the Appwrite fleet table,
/// plus the manual paste flow.
library;

import 'package:flutter/foundation.dart';

import '../core/clock.dart';
import '../core/errors.dart';
import '../core/format.dart';
import '../models/account.dart';
import '../models/app_settings.dart';
import '../models/appwrite_config.dart';
import '../models/fleet_event.dart';
import '../models/fleet_row.dart';
import '../models/fleet_snapshot.dart';
import '../models/fleet_status.dart';
import '../models/token_check.dart';
import '../services/codespace_api.dart';
import '../services/fleet_ledger.dart';
import '../services/quota_store.dart';
import '../services/token_store.dart';
import 'logs_controller.dart';

class AccountsController extends ChangeNotifier {
  AccountsController({
    required this.api,
    required this.tokenStore,
    required this.ledger,
    required this.quota,
    required this.logs,
  });

  final CodespaceApi api;
  final TokenStore tokenStore;
  final FleetLedger ledger;
  final QuotaStore quota;
  final LogsController logs;

  List<Account> _fileAccounts = const [];
  List<Account> _appwriteAccounts = const [];
  FleetSnapshot _fleet = FleetSnapshot.empty;
  AccountSourceKind _source = AccountSourceKind.tokenFile;
  bool _loading = false;
  bool _fetching = false;
  String? _error;
  String _search = '';

  List<Account> get fileAccounts => List.unmodifiable(_fileAccounts);

  List<Account> get appwriteAccounts => List.unmodifiable(_appwriteAccounts);

  /// The last read of the shared table (also feeds the fleet counters).
  FleetSnapshot get fleet => _fleet;

  AccountSourceKind get source => _source;

  bool get loading => _loading;

  bool get fetching => _fetching;

  String? get error => _error;

  String get search => _search;

  String get tokenFileLabel => tokenStore.file.path;

  /// The list the run shows.
  List<Account> get active => switch (_source) {
    AccountSourceKind.tokenFile => _fileAccounts,
    AccountSourceKind.appwrite => _appwriteAccounts,
    AccountSourceKind.turso => _appwriteAccounts,
  };

  /// What the accounts table shows (filtered by the search box).
  List<Account> get filtered {
    final needle = _search.trim().toLowerCase();
    if (needle.isEmpty) {
      return active;
    }
    return [
      for (final account in active)
        if (account.key.toLowerCase().contains(needle) ||
            account.login.toLowerCase().contains(needle) ||
            account.note.toLowerCase().contains(needle))
          account,
    ];
  }

  /// The shared row behind an account, when the Appwrite source is selected.
  FleetRow? fleetRowOf(Account account) {
    for (final row in _fleet.rows) {
      if (row.login.toLowerCase() == account.key.toLowerCase() ||
          row.id == account.key ||
          (account.login.isNotEmpty &&
              row.login.toLowerCase() == account.login.toLowerCase())) {
        return row;
      }
    }
    return null;
  }

  /// Accounts that may run now: not blocked by the monthly quota, and — when
  /// the Appwrite fleet is the source — free and in quota in the shared table.
  List<Account> get eligible => [
    for (final account in active)
      if (quota.accountBlocked(account).isEmpty && _fleetAllows(account))
        account,
  ];

  bool _fleetAllows(Account account) {
    if (_source == AccountSourceKind.tokenFile) {
      return true;
    }
    final row = fleetRowOf(account);
    if (row == null) {
      return true;
    }
    return row.status == FleetStatus.inactive &&
        row.quotaAvailable &&
        row.hasToken;
  }

  int get blockedCount => active.length - eligible.length;

  /// Accounts parked because the monthly quota is used up: the shared table's
  /// `quota = no` rows for the Appwrite source, the local journal blocks
  /// otherwise. ([blockedCount] also counts rows another PC holds and
  /// suspended rows, so it is not the same number while a run is going.)
  int get outOfQuotaCount => _source == AccountSourceKind.tokenFile
      ? blockedCount
      : _fleet.outOfQuota.length;

  /// The earliest reset date among the parked fleet rows, formatted for the
  /// tiles; null when nothing is waiting.
  String? get fleetResetLabel {
    final dates = [
      for (final row in _fleet.outOfQuota)
        if (row.resetAt != null) row.resetAt!,
    ]..sort();
    if (dates.isEmpty) {
      return null;
    }
    return formatDate(dates.first.toLocal());
  }

  List<Account> get blockedAccounts => [
    for (final account in active)
      if (!_fleetAllows(account) || quota.accountBlocked(account).isNotEmpty)
        account,
  ];

  /// Apply one Realtime row change to what is on screen.
  ///
  /// A claim, a release or a quota write made on another PC shows up here
  /// without a Fetch; an event that changes nothing (the same values repeated)
  /// keeps the current snapshot so the table does not rebuild for nothing.
  void applyFleetEvent(FleetEvent event) {
    final next = event.applyTo(_fleet);
    if (identical(next, _fleet)) {
      return;
    }
    _fleet = next;
    _appwriteAccounts = [for (final row in next.rows) row.toAccount()];
    notifyListeners();
  }

  void setSource(AccountSourceKind value) {
    if (_source == value) {
      return;
    }
    _source = value;
    notifyListeners();
  }

  Future<void> loadFile() async {
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      final accounts = await tokenStore.loadAccounts();
      _fileAccounts = accounts;
      final error = tokenStore.lastError;
      if (error != null) {
        _error = error;
        logs.error(error);
      }
      logs.info(
        'loaded ${plural(accounts.length, 'account')} from the token '
        'file (${tokenStore.file.path})',
      );
    } on Object catch (error) {
      _error = '$error';
      logs.error('could not load the token file: $error');
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  Future<void> fetchAppwrite(AppwriteConfig config) async {
    _fetching = true;
    _error = null;
    notifyListeners();
    try {
      final snapshot = await ledger.snapshot(config);
      _fleet = snapshot;
      _appwriteAccounts = [for (final row in snapshot.rows) row.toAccount()];
      for (final warning in snapshot.warnings) {
        logs.warning('fleet: $warning');
      }
      final ready = snapshot.ready.length;
      final inUse = snapshot.inUse.length;
      final suspended = snapshot.suspended.length;
      logs.success(
        'read ${plural(snapshot.rows.length, 'row')} from the '
        'fleet table (${snapshot.total} total): $ready ready, '
        '$inUse in use, ${snapshot.outOfQuota.length} out of quota'
        '${suspended == 0 ? '' : ', $suspended suspended'}.',
      );
    } on Object catch (error) {
      _error = error is ApiError
          ? '${error.message} (HTTP ${error.status})'
          : '$error';
      // Keep the last good rows on screen, but carry the failure so the fleet
      // panel can show why it is stale.
      _fleet = FleetSnapshot(
        rows: _fleet.rows,
        total: _fleet.total,
        error: _error,
      );
      logs.error('could not read the fleet table: $_error');
    } finally {
      _fetching = false;
      notifyListeners();
    }
  }

  /// Verify a pasted token and store it in the token file.
  Future<TokenCheck> addToken(String token, {String note = 'manual'}) async {
    final trimmed = token.trim();
    if (trimmed.isEmpty) {
      return TokenCheck(
        ok: false,
        checkedAt: DateTime.now().toUtc(),
        error: 'paste a token first',
      );
    }
    logs.info('checking ${maskToken(trimmed)} against GitHub ...');
    final check = await api.verify(trimmed);
    if (!check.ok) {
      logs.error(check.error.isEmpty ? 'the token was rejected' : check.error);
      return check;
    }
    final result = await tokenStore.store(trimmed, check, note: note);
    logs.success('token for ${check.login} ${result.message}');
    await loadFile();
    return check;
  }

  Future<bool> removeAccount(Account account) async {
    final removed = await tokenStore.remove(account.key);
    if (removed) {
      logs.warning('removed ${account.key} from the token file');
      await loadFile();
    }
    return removed;
  }

  /// Merge the accounts that may run now into the shared token file, so the
  /// CLI and the browser GUI see the same list. Busy, suspended and
  /// out-of-quota rows are left out: a stale copy would only make the other
  /// tools retry an account the fleet already knows is unusable.
  Future<int> importAppwriteToFile() async {
    final usable = [for (final row in _fleet.ready) row.toAccount()];
    if (usable.isEmpty) {
      logs.warning('there is no free, in-quota account to import.');
      return 0;
    }
    final data = await tokenStore.readRaw();
    final stamp = formatStamp(DateTime.now().toUtc());
    var changed = 0;
    for (final account in usable) {
      final key = account.key.isNotEmpty ? account.key : account.login;
      if (key.isEmpty || account.token.isEmpty) {
        continue;
      }
      final record = data[key] is Map
          ? Map<String, dynamic>.from(data[key] as Map)
          : <String, dynamic>{};
      if ((record['token'] ?? '').toString() != account.token) {
        changed += 1;
      }
      record.putIfAbsent('profile', () => key);
      record.putIfAbsent('created_at', () => stamp);
      record.putIfAbsent(
        'note',
        () => account.note.isEmpty ? 'appwrite' : account.note,
      );
      record['token'] = account.token;
      if (account.login.isNotEmpty) {
        record['login'] = account.login;
      }
      record.putIfAbsent('state', () => 'imported');
      record['source'] = 'appwrite';
      record['updated_at'] = stamp;
      data[key] = record;
    }
    await tokenStore.saveRaw(data);
    logs.success(
      'saved ${plural(usable.length, 'account')} to the '
      'token file (${tokenStore.file.path}); $changed changed.',
    );
    await loadFile();
    return changed;
  }

  void setSearch(String value) {
    if (_search == value) {
      return;
    }
    _search = value;
    notifyListeners();
  }

  String blockedUntil(Account account) => quota.accountBlocked(account);

  void refreshFromStores() => notifyListeners();
}
