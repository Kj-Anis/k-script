/// Small formatting helpers shared by models, services and views.
library;

import 'constants.dart';

/// `ghp_M1utTuJ5...` — never show a whole token in the UI or a log.
String maskToken(String token) {
  if (token.isEmpty) {
    return '-';
  }
  final head = token.length > tokenMaskChars
      ? token.substring(0, tokenMaskChars)
      : token;
  return '$head...(${token.length} chars)';
}

/// `1 account` / `3 accounts`
String plural(int count, String singular, [String? pluralWord]) {
  if (count == 1) {
    return '$count $singular';
  }
  return '$count ${pluralWord ?? '${singular}s'}';
}

/// Trim a long single-line message for a table cell.
String ellipsis(String value, int max) {
  final flat = value.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (flat.length <= max) {
    return flat;
  }
  return '${flat.substring(0, max - 1)}…';
}

/// Round a double for display: `30`, `30.5`.
String number(double value) {
  if (value == value.roundToDouble()) {
    return value.toStringAsFixed(0);
  }
  return value.toStringAsFixed(1);
}
