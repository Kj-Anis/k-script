/// Minimal pure-Dart client for a remote Turso/libSQL database.
///
/// It speaks the libSQL Hrana v2 HTTP pipeline (`POST /v2/pipeline`) over a
/// normal [HttpClient] from [TlsService]; no SDK, no native library and no
/// custom backend are needed. Each call is a stateless HTTPS request:
///
/// ```dart
/// final client = TursoClient(
///   databaseUrl: 'libsql://db-org.region.turso.io',
///   authToken: token,
///   tls: tls,
/// );
/// await client.execute('UPDATE ... RETURNING id');
/// ```
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/errors.dart';
import 'tls_service.dart';

class TursoStatement {
  const TursoStatement(
    this.sql, {
    this.args = const [],
    this.wantRows = true,
  });

  final String sql;
  final List<Object?> args;
  final bool wantRows;
}

class TursoResult {
  const TursoResult({
    this.columns = const [],
    this.rows = const [],
    this.affected = 0,
    this.rowsRead = 0,
    this.rowsWritten = 0,
  });

  final List<String> columns;
  final List<Map<String, dynamic>> rows;
  final int affected;
  final int rowsRead;
  final int rowsWritten;
}

class TursoClient {
  TursoClient({
    required String databaseUrl,
    required String authToken,
    required this.tls,
  })  : _databaseUrl = _normalize(databaseUrl),
        _authToken = authToken.trim();

  final String _databaseUrl;
  final String _authToken;
  final TlsService tls;

  String get databaseUrl => _databaseUrl;

  Uri get _pipelineUri => Uri.parse('$_databaseUrl/v2/pipeline');

  static String _normalize(String value) {
    var url = value.trim().replaceAll(RegExp(r'/+$'), '');
    if (url.startsWith('libsql://')) {
      url = 'https://${url.substring('libsql://'.length)}';
    } else if (url.startsWith('wss://')) {
      url = 'https://${url.substring('wss://'.length)}';
    } else if (url.startsWith('ws://')) {
      url = 'http://${url.substring('ws://'.length)}';
    }
    return url;
  }

  /// Run one SQL statement and return its rows/affected count.
  Future<TursoResult> execute(
    String sql, {
    List<Object?> args = const [],
    bool wantRows = true,
  }) async {
    final results = await batch(
      [TursoStatement(sql, args: args, wantRows: wantRows)],
    );
    return results.first;
  }

  /// Shorthand returning only the rows.
  Future<List<Map<String, dynamic>>> query(
    String sql, {
    List<Object?> args = const [],
  }) async {
    return (await execute(sql, args: args)).rows;
  }

  /// Run several statements in one HTTPS pipeline. With [transaction] true the
  /// statements are wrapped in `BEGIN IMMEDIATE` / `COMMIT`.
  Future<List<TursoResult>> batch(
    List<TursoStatement> statements, {
    bool transaction = false,
  }) async {
    final requests = <Map<String, dynamic>>[];
    if (transaction) {
      requests.add(_executeRequest('BEGIN IMMEDIATE', const [], false));
    }
    for (final statement in statements) {
      requests.add(
        _executeRequest(statement.sql, statement.args, statement.wantRows),
      );
    }
    if (transaction) {
      requests.add(_executeRequest('COMMIT', const [], false));
    }
    requests.add(const {'type': 'close'});

    final payload = utf8.encode(jsonEncode({'requests': requests}));
    final data = await _post(payload);
    final rawResults = data['results'];
    if (rawResults is! List) {
      throw const ApiError(400, '/v2/pipeline', 'unexpected Turso reply');
    }

    final offset = transaction ? 1 : 0;
    final results = <TursoResult>[];
    for (var index = 0; index < statements.length; index++) {
      final raw = index + offset < rawResults.length
          ? rawResults[index + offset]
          : null;
      if (raw is! Map || raw['type'] != 'ok') {
        final message = _pipelineError(raw);
        throw ApiError(400, '/v2/pipeline', message);
      }
      final response = raw['response'];
      if (response is Map && response['type'] == 'execute') {
        results.add(_decodeResult(response['result']));
      } else {
        results.add(const TursoResult());
      }
    }
    return results;
  }

  static Map<String, dynamic> _executeRequest(
    String sql,
    List<Object?> args,
    bool wantRows,
  ) {
    return {
      'type': 'execute',
      'stmt': {
        'sql': sql,
        'args': [for (final arg in args) _encodeArg(arg)],
        'want_rows': wantRows,
      },
    };
  }

  static Map<String, dynamic> _encodeArg(Object? value) {
    if (value == null) {
      return const {'type': 'null'};
    }
    if (value is bool) {
      return {'type': 'integer', 'value': value ? '1' : '0'};
    }
    if (value is int) {
      return {'type': 'integer', 'value': '$value'};
    }
    if (value is double) {
      return {'type': 'float', 'value': value};
    }
    if (value is DateTime) {
      return {'type': 'text', 'value': value.toUtc().toIso8601String()};
    }
    if (value is Map || value is List) {
      return {'type': 'text', 'value': jsonEncode(value)};
    }
    return {'type': 'text', 'value': value.toString()};
  }

  static Object? _decodeCell(Object? cell) {
    if (cell is! Map) {
      return cell;
    }
    final type = cell['type']?.toString();
    final value = cell['value'];
    switch (type) {
      case null:
      case 'null':
        return null;
      case 'integer':
        return value is num ? value.toInt() : int.tryParse('$value');
      case 'float':
        return value is num ? value.toDouble() : double.tryParse('$value');
      case 'text':
        return value?.toString() ?? '';
      case 'blob':
        return value?.toString() ?? '';
      default:
        return value;
    }
  }

  static TursoResult _decodeResult(Object? raw) {
    if (raw is! Map) {
      return const TursoResult();
    }
    final colsRaw = raw['cols'];
    final columns = <String>[
      if (colsRaw is List)
        for (final col in colsRaw)
          if (col is Map) (col['name'] ?? '').toString(),
    ];
    final rows = <Map<String, dynamic>>[];
    final rawRows = raw['rows'];
    if (rawRows is List) {
      for (final row in rawRows) {
        if (row is! List) {
          continue;
        }
        final map = <String, dynamic>{};
        for (var index = 0; index < row.length; index++) {
          final key = index < columns.length ? columns[index] : '$index';
          map[key] = _decodeCell(row[index]);
        }
        rows.add(map);
      }
    }
    int intOf(Object? value) =>
        value is num ? value.toInt() : int.tryParse('$value') ?? 0;
    return TursoResult(
      columns: columns,
      rows: rows,
      affected: intOf(raw['affected_row_count']),
      rowsRead: intOf(raw['rows_read']),
      rowsWritten: intOf(raw['rows_written']),
    );
  }

  static String _pipelineError(Object? raw) {
    if (raw is Map) {
      final error = raw['error'];
      if (error is Map && error['message'] != null) {
        return error['message'].toString();
      }
    }
    return 'Turso statement failed';
  }

  Future<Map<String, dynamic>> _post(List<int> payload) async {
    final uri = _pipelineUri;
    while (true) {
      final client = tls.createClient(timeout: const Duration(seconds: 30));
      try {
        final request = await client
            .postUrl(uri)
            .timeout(const Duration(seconds: 30));
        request.headers.set('Authorization', 'Bearer $_authToken');
        request.headers.set(HttpHeaders.acceptHeader, 'application/json');
        request.headers.contentType = ContentType.json;
        request.headers.contentLength = payload.length;
        request.add(payload);
        final response = await request.close().timeout(
          const Duration(seconds: 30),
        );
        final body = await response
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 30));
        if (response.statusCode >= 400) {
          throw ApiError(
            response.statusCode,
            uri.path,
            _messageOf(body) ?? 'Turso returned HTTP ${response.statusCode}',
          );
        }
        if (body.trim().isEmpty) {
          return const {};
        }
        final decoded = jsonDecode(body);
        if (decoded is! Map) {
          throw ApiError(
            response.statusCode,
            uri.path,
            'unexpected Turso reply',
          );
        }
        return Map<String, dynamic>.from(decoded);
      } on HandshakeException catch (error) {
        if (tls.nextSource()) {
          continue;
        }
        throw ApiError(
          0,
          uri.path,
          'TLS verification failed for the Turso endpoint: ${error.message}',
        );
      } on SocketException catch (error) {
        throw ApiError(0, uri.path, error.message);
      } on TimeoutException {
        throw ApiError(0, uri.path, 'the Turso request timed out');
      } finally {
        client.close(force: true);
      }
    }
  }

  static String? _messageOf(String body) {
    try {
      final data = jsonDecode(body);
      if (data is Map && data['message'] != null) {
        return data['message'].toString();
      }
      if (data is Map && data['error'] != null) {
        return data['error'].toString();
      }
    } on Object {
      // not JSON
    }
    return null;
  }
}
