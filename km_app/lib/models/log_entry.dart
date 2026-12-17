/// A line in the in-app console.
library;

import '../core/clock.dart';

enum LogLevel {
  debug('debug'),
  info('info'),
  success('ok'),
  warning('warn'),
  error('error');

  const LogLevel(this.label);

  final String label;
}

class LogEntry {
  LogEntry({
    required this.at,
    required this.message,
    this.level = LogLevel.info,
    this.account,
  });

  final DateTime at;
  final String message;
  final LogLevel level;

  /// The account this line belongs to, when a parallel worker produced it.
  final String? account;

  String get timeLabel => formatTime(at.toLocal());

  /// `[09:41:05] [mapi299] creating a codespace ...`
  String get line {
    final who = account == null || account!.isEmpty ? '' : '[${account!}] ';
    return '[$timeLabel] $who$message';
  }

  bool matches(String query) {
    if (query.trim().isEmpty) {
      return true;
    }
    final needle = query.trim().toLowerCase();
    return message.toLowerCase().contains(needle) ||
        (account ?? '').toLowerCase().contains(needle) ||
        level.label.contains(needle);
  }
}
