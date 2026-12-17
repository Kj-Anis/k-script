/// One row of `codespaces-quota.json` / `codespaces-quota.csv`.
///
/// The JSON is the source of truth; the CSV exists because `gui/` still reads
/// it. Both layouts are kept byte-compatible with the Python tools.
library;

class QuotaEntry {
  QuotaEntry(this.key, this.data);

  final String key;
  final Map<String, dynamic> data;

  /// The GUI writes `blocked: true`, the CLI writes `quota: blocked`.
  bool get blocked =>
      data['blocked'] == true ||
      (data['quota'] ?? '').toString().toLowerCase() == 'blocked';

  String get quota {
    final value = (data['quota'] ?? 'unknown').toString().trim().toLowerCase();
    return value.isEmpty ? 'unknown' : value;
  }

  String get until => (data['until'] ?? '').toString();

  String get note => (data['note'] ?? '').toString();

  String get account => (data['github_account'] ?? '').toString();

  String get checkedAt =>
      (data['checked'] ?? data['checked_at'] ?? '').toString();

  String get since => (data['since'] ?? '').toString();

  /// `blocked until 2027-01-01`, `ok`, `unknown`.
  String get display {
    if (!blocked) {
      return quota == 'unknown' ? 'unknown' : quota;
    }
    return until.isEmpty ? 'blocked' : 'blocked until $until';
  }

  Map<String, String> toCsvRow({String? effectiveUntil, String? effectiveQuota}) {
    return {
      'profile': key,
      'brave_profile': '',
      'github_account': account,
      'codespace_quota': effectiveQuota ?? (blocked ? 'blocked' : quota),
      'checked_at': checkedAt,
      'skip_until': effectiveUntil ?? '',
      'note': note,
    };
  }

  factory QuotaEntry.fromCsvRow(Map<String, String> row) {
    final quota = (row['codespace_quota'] ?? 'unknown').trim().toLowerCase();
    final blocked = quota == 'blocked';
    return QuotaEntry((row['profile'] ?? '').trim(), {
      'github_account': (row['github_account'] ?? '').trim(),
      'quota': quota.isEmpty ? 'unknown' : quota,
      'blocked': blocked,
      'until': blocked ? (row['skip_until'] ?? '').trim() : '',
      'note': (row['note'] ?? '').trim(),
      'checked_at': (row['checked_at'] ?? '').trim(),
    });
  }
}
