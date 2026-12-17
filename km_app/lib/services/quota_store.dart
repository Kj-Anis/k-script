/// Persistence of the shared quota files, compatible with both the CLI and the
/// browser GUI (`codespaces-quota.json`, `codespaces-quota.csv`).
library;

import 'dart:convert';
import 'dart:io';

import '../core/clock.dart';
import '../core/csv.dart';
import '../core/paths.dart';
import '../models/account.dart';
import '../models/quota_entry.dart';

class QuotaStore {
  QuotaStore({
    required this.jsonFile,
    required this.csvFile,
    required this.clock,
  });

  factory QuotaStore.inDirectory(String dir, Clock clock) => QuotaStore(
        jsonFile: File(joinPath(dir, 'codespaces-quota.json')),
        csvFile: File(joinPath(dir, 'codespaces-quota.csv')),
        clock: clock,
      );

  final File jsonFile;
  final File csvFile;
  final Clock clock;

  final Map<String, QuotaEntry> _entries = <String, QuotaEntry>{};

  String? loadError;

  bool get isEmpty => _entries.isEmpty;

  List<QuotaEntry> get entries {
    final keys = _entries.keys.toList()..sort();
    return [for (final key in keys) _entries[key]!];
  }

  Iterable<QuotaEntry> get blocked =>
      entries.where((entry) => blockedUntil(entry.key).isNotEmpty);

  QuotaEntry? entry(String key) => _entries[key];

  /// The JSON file first; the CSV is the fallback when the JSON is missing or
  /// unreadable, exactly like `load_quota_state()`.
  Future<void> load() async {
    _entries.clear();
    loadError = null;
    try {
      if (await jsonFile.exists()) {
        final text = await jsonFile.readAsString();
        final data = jsonDecode(text);
        if (data is Map) {
          data.forEach((key, value) {
            if (value is Map) {
              _entries['$key'] =
                  QuotaEntry('$key', Map<String, dynamic>.from(value));
            }
          });
        }
      }
    } on Object catch (error) {
      loadError = 'could not read ${jsonFile.path}: $error';
      _entries.clear();
    }

    if (_entries.isNotEmpty) {
      return;
    }
    try {
      if (await csvFile.exists()) {
        final text = await csvFile.readAsString();
        for (final row in csvRecords(text)) {
          final entry = QuotaEntry.fromCsvRow(row);
          if (entry.key.isNotEmpty) {
            _entries[entry.key] = entry;
          }
        }
      }
    } on Object catch (error) {
      loadError = 'could not read ${csvFile.path}: $error';
    }
  }

  /// The reset date while this account may not run, or an empty string.
  ///
  /// A block whose date has passed is cleared in memory (monthly reset), so the
  /// account is re-checked on its next entry.
  String blockedUntil(String key) {
    final item = _entries[key];
    if (item == null || !item.blocked) {
      return '';
    }
    final until = item.until;
    final today = formatDate(clock.nowUtc());
    if (until.isNotEmpty && until.compareTo(today) <= 0) {
      item.data['quota'] = 'unknown';
      item.data['blocked'] = false;
      item.data['until'] = '';
      return '';
    }
    return until.isNotEmpty ? until : 'the next monthly reset';
  }

  /// Check the token-file key first, then the GitHub login.
  String accountBlocked(Account account) {
    for (final key in [account.key, account.login]) {
      if (key.trim().isEmpty) {
        continue;
      }
      final until = blockedUntil(key);
      if (until.isNotEmpty) {
        return until;
      }
    }
    return '';
  }

  /// The earliest reset date among blocked accounts, or the next month.
  String? get nextReset {
    final dates = entries
        .map((entry) => blockedUntil(entry.key))
        .where((until) => until.isNotEmpty && until.startsWith('20'))
        .toList()
      ..sort();
    if (dates.isNotEmpty) {
      return dates.first;
    }
    return null;
  }

  Future<void> markBlocked(
    String key,
    String reason, {
    String account = '',
  }) async {
    final item = _entries.putIfAbsent(key, () => QuotaEntry(key, {}));
    final stamp = formatStamp(clock.nowUtc());
    final existingSince = item.data['since']?.toString() ?? '';
    item.data.addAll({
      'github_account':
          account.isNotEmpty ? account : (item.data['github_account'] ?? ''),
      'quota': 'blocked',
      'blocked': true,
      'since': existingSince.isNotEmpty ? existingSince : stamp,
      'until': nextQuotaReset(clock.nowUtc()),
      'checked': stamp,
      'checked_at': stamp,
      'note': reason.length > 300 ? reason.substring(0, 300) : reason,
    });
    await write();
  }

  Future<void> markOk(String key, {String account = ''}) async {
    final item = _entries.putIfAbsent(key, () => QuotaEntry(key, {}));
    final stamp = formatStamp(clock.nowUtc());
    item.data.addAll({
      'github_account':
          account.isNotEmpty ? account : (item.data['github_account'] ?? ''),
      'quota': 'ok',
      'blocked': false,
      'since': '',
      'until': '',
      'checked': stamp,
      'checked_at': stamp,
      'note': '',
    });
    await write();
  }

  /// Record a read-only quota scan result (no block decision).
  Future<void> touch(
    String key, {
    required String account,
    String? quota,
    String? until,
  }) async {
    final item = _entries.putIfAbsent(key, () => QuotaEntry(key, {}));
    final stamp = formatStamp(clock.nowUtc());
    item.data['github_account'] = account;
    item.data['checked_at'] = stamp;
    item.data['checked'] = stamp;
    if (quota != null) {
      item.data['quota'] = quota;
    }
    if (until != null) {
      item.data['until'] = until;
    }
    item.data.putIfAbsent('quota', () => 'unknown');
    item.data.putIfAbsent('until', () => '');
    await write();
  }

  /// Save both formats atomically (JSON first: it is the source of truth).
  Future<void> write() async {
    await _writeJson();
    await _writeCsv();
  }

  Future<void> _writeJson() async {
    final map = <String, dynamic>{
      for (final entry in entries) entry.key: entry.data,
    };
    final text = '${const JsonEncoder.withIndent('  ').convert(map)}\n';
    try {
      await _atomicWrite(jsonFile, text);
    } on Object catch (error) {
      loadError = 'could not write ${jsonFile.path}: $error';
    }
  }

  Future<void> _writeCsv() async {
    if (_entries.isEmpty) {
      return;
    }
    final header = [
      'profile',
      'brave_profile',
      'github_account',
      'codespace_quota',
      'checked_at',
      'skip_until',
      'note',
    ];
    final rows = <List<String>>[];
    for (final entry in entries) {
      final blockedDate = blockedUntil(entry.key);
      final isBlocked = blockedDate.isNotEmpty;
      final row = entry.toCsvRow(
        effectiveUntil: isBlocked ? entry.until : '',
        effectiveQuota: isBlocked ? 'blocked' : entry.quota,
      );
      rows.add([for (final name in header) row[name] ?? '']);
    }
    try {
      await _atomicWrite(csvFile, writeCsv(header, rows));
    } on Object catch (error) {
      loadError = 'could not write ${csvFile.path}: $error';
    }
  }

  Future<void> _atomicWrite(File file, String text) async {
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    if (await file.exists()) {
      await file.delete();
    }
    await tmp.rename(file.path);
  }
}
