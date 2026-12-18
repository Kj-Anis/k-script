/// One row of the Appwrite `github_accounts` table: a GitHub account plus the
/// state the fleet needs to share it between several KM instances.
///
/// The row doubles as the GitToken app's account record, so the columns it owns
/// (`login`, `token`, `userId`, the two verified timestamps) are left untouched;
/// KM only writes the columns it added (`status`, `quota`, `resetAt`,
/// `claimedBy`, `claimedAt`, `lastRunAt`, `lastResult`).
library;

import 'account.dart';
import 'fleet_status.dart';

/// Appwrite column names. Kept in one place so the REST client, the tests and
/// the README cannot drift apart.
abstract final class FleetColumns {
  static const login = 'login';
  static const token = 'token';
  static const status = 'status';
  static const quota = 'quota';
  static const resetAt = 'resetAt';
  static const claimedBy = 'claimedBy';
  static const claimedAt = 'claimedAt';
  static const lastRunAt = 'lastRunAt';
  static const lastResult = 'lastResult';

  /// Required by the table, filled in by KM when it creates a row.
  static const userId = 'userId';
  static const firstVerifiedAt = 'firstVerifiedAt';
  static const lastVerifiedAt = 'lastVerifiedAt';
}

class FleetRow {
  const FleetRow({
    required this.id,
    required this.login,
    required this.token,
    this.status = FleetStatus.inactive,
    this.quotaAvailable = true,
    this.resetAt,
    this.claimedBy = '',
    this.claimedAt,
    this.lastRunAt,
    this.lastResult = '',
  });

  /// The Appwrite `$id` of the row.
  final String id;
  final String login;
  final String token;
  final FleetStatus status;

  /// `false` once GitHub reported the monthly Codespaces budget is gone.
  final bool quotaAvailable;

  /// When the quota comes back (the 1st of the next month), null when unknown.
  final DateTime? resetAt;

  /// Which KM instance holds the account, empty when nobody does.
  final String claimedBy;
  final DateTime? claimedAt;
  final DateTime? lastRunAt;
  final String lastResult;

  bool get hasToken => token.trim().isNotEmpty;

  bool get isFree => status == FleetStatus.inactive && hasToken;

  /// True when both rows carry exactly the same values. Used to skip a rebuild
  /// when Realtime pushes a heartbeat that changed nothing.
  bool sameAs(FleetRow other) =>
      id == other.id &&
      login == other.login &&
      token == other.token &&
      status == other.status &&
      quotaAvailable == other.quotaAvailable &&
      resetAt == other.resetAt &&
      claimedBy == other.claimedBy &&
      claimedAt == other.claimedAt &&
      lastRunAt == other.lastRunAt &&
      lastResult == other.lastResult;

  /// The pipeline / accounts table view of this row.
  Account toAccount() => Account(
    key: login.isEmpty ? id : login,
    token: token,
    login: login,
    note: lastResult,
    source: AccountSource.appwrite,
  );

  /// A claim older than [staleAfter] is treated as abandoned: the PC that took
  /// it crashed or was powered off without releasing the account.
  bool isStale(DateTime now, Duration staleAfter) {
    if (status != FleetStatus.active) {
      return false;
    }
    final taken = claimedAt;
    return taken == null || now.difference(taken) > staleAfter;
  }

  /// The quota may be used again: either it was never used up, or the monthly
  /// reset date has passed.
  bool quotaUsableAt(DateTime now) {
    if (quotaAvailable) {
      return true;
    }
    final reset = resetAt;
    return reset != null && !reset.isAfter(now);
  }

  FleetRow copyWith({
    String? login,
    String? token,
    FleetStatus? status,
    bool? quotaAvailable,
    DateTime? resetAt,
    bool clearReset = false,
    String? claimedBy,
    DateTime? claimedAt,
    bool clearClaimTime = false,
    DateTime? lastRunAt,
    String? lastResult,
  }) {
    return FleetRow(
      id: id,
      login: login ?? this.login,
      token: token ?? this.token,
      status: status ?? this.status,
      quotaAvailable: quotaAvailable ?? this.quotaAvailable,
      resetAt: clearReset ? null : (resetAt ?? this.resetAt),
      claimedBy: claimedBy ?? this.claimedBy,
      claimedAt: clearClaimTime ? null : (claimedAt ?? this.claimedAt),
      lastRunAt: lastRunAt ?? this.lastRunAt,
      lastResult: lastResult ?? this.lastResult,
    );
  }

  /// The `data` payload for a PATCH that claims this row.
  Map<String, dynamic> claimPayload(String machine, DateTime now) => {
    FleetColumns.status: FleetStatus.active.wire,
    FleetColumns.claimedBy: machine,
    FleetColumns.claimedAt: isoStamp(now),
    FleetColumns.lastRunAt: isoStamp(now),
  };

  /// The `data` payload for a PATCH that gives the row back.
  Map<String, dynamic> releasePayload({
    required DateTime now,
    required FleetStatus status,
    required bool quotaAvailable,
    DateTime? resetAt,
    required String result,
  }) => {
    FleetColumns.status: status.wire,
    FleetColumns.quota: quotaAvailable ? 'yes' : 'no',
    FleetColumns.resetAt: resetAt == null ? null : isoStamp(resetAt),
    FleetColumns.claimedBy: '',
    FleetColumns.claimedAt: null,
    FleetColumns.lastRunAt: isoStamp(now),
    FleetColumns.lastResult: result,
  };

  /// Everything a `POST /rows` needs. The GitToken columns the table requires
  /// are filled with the login itself and the current time, which keeps the
  /// other app happy without asking the user for values it does not have.
  Map<String, dynamic> createPayload(DateTime now) => {
    FleetColumns.login: login,
    FleetColumns.token: token,
    FleetColumns.status: status.wire,
    FleetColumns.quota: quotaAvailable ? 'yes' : 'no',
    FleetColumns.userId: login,
    FleetColumns.firstVerifiedAt: isoStamp(now),
    FleetColumns.lastVerifiedAt: isoStamp(now),
    if (resetAt != null) FleetColumns.resetAt: isoStamp(resetAt!),
  };

  factory FleetRow.fromJson(Map<String, dynamic> json) {
    return FleetRow(
      id: (json['\$id'] ?? json['id'] ?? '').toString(),
      login: _text(json[FleetColumns.login]),
      token: _text(json[FleetColumns.token]),
      status: FleetStatus.parse(json[FleetColumns.status]),
      quotaAvailable: _text(json[FleetColumns.quota]).toLowerCase() != 'no',
      resetAt: parseStamp(json[FleetColumns.resetAt]),
      claimedBy: _text(json[FleetColumns.claimedBy]),
      claimedAt: parseStamp(json[FleetColumns.claimedAt]),
      lastRunAt: parseStamp(json[FleetColumns.lastRunAt]),
      lastResult: _text(json[FleetColumns.lastResult]),
    );
  }

  static String _text(Object? value) =>
      value == null ? '' : value.toString().trim();
}

/// Appwrite wants ISO 8601 with a zone; UTC keeps the fleet on one clock.
///
/// The explicit `+00:00` offset is the format Appwrite itself returns, and it
/// keeps a trailing `Z` from being rejected by older datetime validators.
String isoStamp(DateTime value) {
  final utc = value.toUtc();
  final millis = DateTime.utc(utc.year, utc.month, utc.day, utc.hour,
      utc.minute, utc.second, utc.millisecond);
  final text = millis.toIso8601String();
  return '${text.substring(0, text.length - 1)}+00:00';
}

/// Parse an Appwrite datetime (`2026-12-18T00:00:00.000+00:00`).
DateTime? parseStamp(Object? value) {
  if (value == null) {
    return null;
  }
  final text = value.toString().trim();
  if (text.isEmpty) {
    return null;
  }
  return DateTime.tryParse(text)?.toUtc();
}
