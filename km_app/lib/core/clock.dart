/// Time handling. The device clock is not trusted for the quota reset date;
/// the GitHub `Date` header anchors an internet clock instead.
library;

/// A source of UTC time.
abstract class Clock {
  const Clock();

  DateTime nowUtc();

  /// Local time for display.
  DateTime nowLocal() => nowUtc().toLocal();
}

class SystemClock extends Clock {
  const SystemClock();

  @override
  DateTime nowUtc() => DateTime.now().toUtc();
}

/// Wall clock corrected by GitHub's `Date` header.
///
/// The offset is applied to a monotonic [Stopwatch], so a later local clock
/// change cannot move the reset date either.
class InternetClock extends Clock {
  InternetClock([this._fallback = const SystemClock()]);

  final Clock _fallback;
  final Stopwatch _uptime = Stopwatch()..start();

  DateTime? _anchorUtc;
  Duration _anchorUptime = Duration.zero;

  bool get isSynced => _anchorUtc != null;

  DateTime? get syncedAt => _anchorUtc;

  /// Trust [serverUtc] from now on.
  void anchor(DateTime serverUtc) {
    _anchorUtc = serverUtc.toUtc();
    _anchorUptime = _uptime.elapsed;
  }

  void reset() {
    _anchorUtc = null;
    _anchorUptime = Duration.zero;
  }

  @override
  DateTime nowUtc() {
    final anchor = _anchorUtc;
    if (anchor == null) {
      return _fallback.nowUtc();
    }
    return anchor.add(_uptime.elapsed - _anchorUptime);
  }

  /// `2026-12-17 09:41:05 UTC`
  String stamp() => formatStamp(nowUtc());
}

String _two(int value) => value.toString().padLeft(2, '0');

/// `2026-12-17`
String formatDate(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-${_two(value.month)}-${_two(value.day)}';

/// `2026-12-17 09:41:05 UTC`
String formatStamp(DateTime value) =>
    '${formatDate(value)} ${_two(value.hour)}:${_two(value.minute)}:'
    '${_two(value.second)} UTC';

/// `09:41`
String formatClock(DateTime value) => '${_two(value.hour)}:${_two(value.minute)}';

/// `09:41:05`
String formatTime(DateTime value) =>
    '${_two(value.hour)}:${_two(value.minute)}:${_two(value.second)}';

/// The 1st of next month: the reset date the CLI records in the quota files.
String nextQuotaReset([DateTime? today]) {
  final day = today ?? DateTime.now().toUtc();
  if (day.month == 12) {
    return '${day.year + 1}-01-01';
  }
  return '${day.year}-${_two(day.month + 1)}-01';
}

/// [nextQuotaResetMoment] as a UTC instant (midnight on the 1st of next month),
/// the value the fleet table keeps in `resetAt`.
DateTime nextQuotaResetMoment([DateTime? today]) {
  final day = today ?? DateTime.now().toUtc();
  return DateTime.utc(day.month == 12 ? day.year + 1 : day.year,
      day.month == 12 ? 1 : day.month + 1, 1);
}

/// Parse `Wed, 21 Oct 2015 07:28:00 GMT` (the HTTP Date header).
///
/// `DateTime.parse` only understands ISO 8601, so the RFC 1123 form GitHub
/// sends is decoded by hand. ISO input is still accepted for tests.
DateTime? parseHttpDate(String? header) {
  if (header == null || header.trim().isEmpty) {
    return null;
  }
  final text = header.trim();
  final direct = DateTime.tryParse(text);
  if (direct != null) {
    return direct.toUtc();
  }
  final match = RegExp(
    r'(\d{1,2})\s+([A-Za-z]{3})\s+(\d{4})\s+'
    r'(\d{2}):(\d{2}):(\d{2})',
  ).firstMatch(text);
  if (match == null) {
    return null;
  }
  const months = {
    'jan': 1,
    'feb': 2,
    'mar': 3,
    'apr': 4,
    'may': 5,
    'jun': 6,
    'jul': 7,
    'aug': 8,
    'sep': 9,
    'oct': 10,
    'nov': 11,
    'dec': 12,
  };
  final month = months[match.group(2)!.toLowerCase()];
  if (month == null) {
    return null;
  }
  return DateTime.utc(
    int.parse(match.group(3)!),
    month,
    int.parse(match.group(1)!),
    int.parse(match.group(4)!),
    int.parse(match.group(5)!),
    int.parse(match.group(6)!),
  );
}

/// Human friendly duration, e.g. `1h 05m` or `12s`.
String formatDuration(Duration value) {
  final seconds = value.inSeconds.abs();
  if (seconds < 60) {
    return '${seconds}s';
  }
  final minutes = seconds ~/ 60;
  if (minutes < 60) {
    return '${minutes}m ${_two(seconds % 60)}s';
  }
  final hours = minutes ~/ 60;
  return '${hours}h ${_two(minutes % 60)}m';
}
