/// Minimal RFC 4180 CSV support; the quota files are shared with `gui/`, so the
/// column names and quoting must stay compatible.
library;

String _quote(String value) {
  if (value.contains(',') ||
      value.contains('"') ||
      value.contains('\n') ||
      value.contains('\r')) {
    return '"${value.replaceAll('"', '""')}"';
  }
  return value;
}

/// Serialise rows (header first) with CRLF line endings.
String writeCsv(List<String> header, List<List<String>> rows) {
  final lines = <String>[
    header.map(_quote).join(','),
    for (final row in rows) row.map(_quote).join(','),
  ];
  return '${lines.join('\r\n')}\r\n';
}

/// Parse a CSV document into rows of fields.
List<List<String>> parseCsv(String input) {
  final rows = <List<String>>[];
  var row = <String>[];
  final field = StringBuffer();
  var inQuotes = false;
  var index = 0;

  void endField() {
    row.add(field.toString());
    field.clear();
  }

  void endRow() {
    endField();
    rows.add(row);
    row = <String>[];
  }

  while (index < input.length) {
    final char = input[index];
    if (inQuotes) {
      if (char == '"') {
        final next = index + 1 < input.length ? input[index + 1] : '';
        if (next == '"') {
          field.write('"');
          index += 2;
          continue;
        }
        inQuotes = false;
        index += 1;
        continue;
      }
      field.write(char);
      index += 1;
      continue;
    }
    if (char == '"') {
      inQuotes = true;
      index += 1;
      continue;
    }
    if (char == ',') {
      endField();
      index += 1;
      continue;
    }
    if (char == '\r') {
      index += 1;
      if (index < input.length && input[index] == '\n') {
        index += 1;
      }
      endRow();
      continue;
    }
    if (char == '\n') {
      index += 1;
      endRow();
      continue;
    }
    field.write(char);
    index += 1;
  }

  if (field.isNotEmpty || row.isNotEmpty) {
    endRow();
  }
  // Drop a trailing empty row produced by a final newline.
  if (rows.isNotEmpty && rows.last.length == 1 && rows.last.first.isEmpty) {
    rows.removeLast();
  }
  return rows;
}

/// CSV text to header-keyed maps.
List<Map<String, String>> csvRecords(String input) {
  final rows = parseCsv(input);
  if (rows.isEmpty) {
    return const [];
  }
  final header = rows.first;
  return [
    for (final row in rows.skip(1))
      {
        for (var i = 0; i < header.length; i++)
          header[i]: i < row.length ? row[i] : '',
      },
  ];
}
