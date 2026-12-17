/// POSIX shell quoting, the Dart port of `shlex.quote`.
library;

final RegExp _safe = RegExp(r'^[A-Za-z0-9_@%+=:,./-]+$');

String shellQuote(String value) {
  if (value.isEmpty) {
    return "''";
  }
  if (_safe.hasMatch(value)) {
    return value;
  }
  return "'${value.replaceAll("'", "'\"'\"'")}'";
}
