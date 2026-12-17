/// The in-app console: a bounded log buffer with filtering and export.
library;

import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/clock.dart';
import '../core/constants.dart';
import '../models/log_entry.dart';

class LogsController extends ChangeNotifier {
  LogsController({required this.clock});

  final Clock clock;

  final List<LogEntry> _entries = <LogEntry>[];

  bool autoScroll = true;
  String query = '';
  LogLevel? minimumLevel;

  List<LogEntry> get entries => List.unmodifiable(_entries);

  List<LogEntry> get visible {
    return [
      for (final entry in _entries)
        if ((minimumLevel == null ||
                entry.level.index >= minimumLevel!.index) &&
            entry.matches(query))
          entry,
    ];
  }

  /// The whole buffer as text, for the copy button and the saved log.
  String get text => _entries.map((entry) => entry.line).join('\n');

  bool get isEmpty => _entries.isEmpty;

  void add(
    String message, {
    LogLevel level = LogLevel.info,
    String? account,
  }) {
    _entries.add(LogEntry(
      at: clock.nowUtc(),
      message: message,
      level: level,
      account: account,
    ));
    if (_entries.length > logBufferSize) {
      _entries.removeRange(0, _entries.length - logBufferSize);
    }
    notifyListeners();
  }

  void info(String message, {String? account}) =>
      add(message, account: account);

  void success(String message, {String? account}) =>
      add(message, level: LogLevel.success, account: account);

  void warning(String message, {String? account}) =>
      add(message, level: LogLevel.warning, account: account);

  void error(String message, {String? account}) =>
      add(message, level: LogLevel.error, account: account);

  void clear() {
    _entries.clear();
    notifyListeners();
  }

  void setQuery(String value) {
    if (query == value) {
      return;
    }
    query = value;
    notifyListeners();
  }

  void setMinimumLevel(LogLevel? level) {
    if (minimumLevel == level) {
      return;
    }
    minimumLevel = level;
    notifyListeners();
  }

  void setAutoScroll(bool value) {
    if (autoScroll == value) {
      return;
    }
    autoScroll = value;
    notifyListeners();
  }

  Future<File?> saveTo(File file) async {
    try {
      await file.parent.create(recursive: true);
      await file.writeAsString('$text\n', flush: true);
      return file;
    } on Object catch (error) {
      add('could not save the log: $error', level: LogLevel.error);
      return null;
    }
  }
}
