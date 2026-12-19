/// Read and write the shared fleet table through the Appwrite TablesDB REST
/// API.
///
/// Everything goes through `/tablesdb/{db}/tables/{table}/rows`, the same
/// endpoint the `appwrite tablesdb` CLI uses. No SDK, no plugin: one HTTPS
/// client from [TlsService] and the project id plus an API key.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/errors.dart';
import '../models/appwrite_config.dart';
import '../models/fleet_row.dart';
import '../models/fleet_snapshot.dart';
import 'fleet_source.dart';
import 'tls_service.dart';

/// Everything Appwrite needs, in the shape the server returns.
class AppwriteSource extends FleetSource {
  AppwriteSource({required this.tls});

  final TlsService tls;

  @override
  Future<FleetSnapshot> fetch(AppwriteConfig config, {String? status}) async {
    final errors = config.validate();
    if (errors.isNotEmpty) {
      throw PipelineException(errors.first);
    }
    final first = await _request(
      config,
      'GET',
      config.rowsPath(offset: 0, status: status),
    );
    final total = _int(first['total']);
    final firstChunk = _rowsOf(first);
    final chunks = <List<Map<String, dynamic>>>[firstChunk];

    // A full first page with more rows to come: fetch the remaining pages in
    // parallel (bounded) instead of one round trip after another.
    if (firstChunk.length >= config.pageSize && firstChunk.length < total) {
      final pageCount = ((total + config.pageSize - 1) ~/ config.pageSize)
          .clamp(1, 50);
      final pageOffsets = <int>[
        for (var page = 1; page < pageCount; page++) page * config.pageSize,
      ];
      final pages = <int, List<Map<String, dynamic>>>{};
      var next = 0;
      Future<void> worker() async {
        while (true) {
          final index = next++;
          if (index >= pageOffsets.length) {
            return;
          }
          final offset = pageOffsets[index];
          final data = await _request(
            config,
            'GET',
            config.rowsPath(offset: offset, status: status),
          );
          pages[index] = _rowsOf(data);
        }
      }

      final workers = pageOffsets.length < 6 ? pageOffsets.length : 6;
      await Future.wait([for (var i = 0; i < workers; i++) worker()]);
      for (var index = 0; index < pageOffsets.length; index++) {
        final chunk = pages[index] ?? const <Map<String, dynamic>>[];
        chunks.add(chunk);
        if (chunk.isEmpty || chunk.length < config.pageSize) {
          break;
        }
      }
    }

    final rows = <FleetRow>[];
    final warnings = <String>[];
    final seen = <String>{};
    for (final chunk in chunks) {
      if (chunk.isEmpty) {
        break;
      }
      for (final item in chunk) {
        final row = mapRow(item, warnings);
        if (row == null) {
          continue;
        }
        if (seen.add(row.id)) {
          rows.add(row);
        }
      }
      if (chunk.length < config.pageSize) {
        break;
      }
    }
    return FleetSnapshot(rows: rows, total: total, warnings: warnings);
  }

  @override
  Future<FleetRow?> getRow(AppwriteConfig config, String id) async {
    final data = await _request(config, 'GET', config.rowPath(id));
    final row = mapRow(data, null);
    return row;
  }

  @override
  Future<FleetRow> updateRow(
    AppwriteConfig config,
    String id,
    Map<String, dynamic> data,
  ) async {
    final body = await _request(
      config,
      'PATCH',
      config.rowPath(id),
      payload: {'data': data},
    );
    return mapRow(body, null) ?? FleetRow(id: id, login: '', token: '');
  }

  @override
  Future<FleetRow> createRow(
    AppwriteConfig config,
    Map<String, dynamic> data, {
    String? rowId,
  }) async {
    final body = await _request(
      config,
      'POST',
      config.rowsBasePath,
      payload: {
        if (rowId != null && rowId.trim().isNotEmpty) 'rowId': rowId.trim(),
        'data': data,
      },
    );
    return mapRow(body, null) ??
        FleetRow(id: rowId ?? '', login: '', token: '');
  }

  /// Claim a row through an Appwrite transaction.
  ///
  /// Two PCs that both think a row is free stage their claim in separate
  /// transactions; both see 200, but the first `commit` wins and the second is
  /// answered with `409 transaction_conflict`. That is the compare-and-set the
  /// fleet needs: the loser returns null and moves to the next account instead
  /// of running a token somebody else is already using.
  ///
  /// A server without the transactions API falls back to write-and-read-back.
  @override
  Future<FleetRow?> claimRow(
    AppwriteConfig config,
    String id,
    Map<String, dynamic> data,
    String machine,
  ) async {
    final String transaction;
    try {
      transaction = (await _request(
        config,
        'POST',
        config.transactionsPath,
        payload: const <String, dynamic>{},
      ))['\$id']?.toString() ??
          '';
    } on ApiError catch (error) {
      if (error.status == 404 || error.status == 405 || error.status == 501) {
        return super.claimRow(config, id, data, machine);
      }
      rethrow;
    }
    if (transaction.isEmpty) {
      return super.claimRow(config, id, data, machine);
    }

    try {
      await _request(
        config,
        'PATCH',
        config.rowPath(id),
        payload: {'transactionId': transaction, 'data': data},
      );
      await _request(
        config,
        'PATCH',
        config.transactionPath(transaction),
        payload: const {'commit': true},
      );
    } on ApiError catch (error) {
      await _rollback(config, transaction);
      if (error.status == 409) {
        return null;
      }
      rethrow;
    }

    final fresh = await getRow(config, id);
    if (fresh == null || fresh.claimedBy != machine) {
      return null;
    }
    return fresh;
  }

  /// Best effort: a transaction that was never committed expires on its own
  /// after a few minutes, and Appwrite answers 400 when it is already gone.
  Future<void> _rollback(AppwriteConfig config, String transaction) async {
    try {
      await _request(
        config,
        'PATCH',
        config.transactionPath(transaction),
        payload: const {'rollback': true},
      );
    } on Object {
      // Nothing to do: the conflict already decided the outcome.
    }
  }

  /// One HTTP round trip. Non-2xx becomes an [ApiError] carrying Appwrite's
  /// `message`, and TLS sources are walked the same way the GitHub client
  /// does, so a trimmed trust store recovers instead of failing every call.
  Future<Map<String, dynamic>> _request(
    AppwriteConfig config,
    String method,
    String path, {
    Map<String, dynamic>? payload,
  }) async {
    final uri = Uri.parse('${config.normalizedEndpoint}$path');
    while (true) {
      final client = tls.createClient(timeout: const Duration(seconds: 30));
      try {
        final request = await client
            .openUrl(method, uri)
            .timeout(const Duration(seconds: 30));
        request.headers.set('X-Appwrite-Project', config.projectId.trim());
        request.headers.set('X-Appwrite-Key', config.apiKey.trim());
        request.headers.set(
          'X-Appwrite-Response-Format',
          appwriteResponseFormat,
        );
        request.headers.set(HttpHeaders.acceptHeader, 'application/json');
        if (payload != null) {
          final bytes = utf8.encode(jsonEncode(payload));
          request.headers.contentType = ContentType.json;
          request.headers.contentLength = bytes.length;
          request.add(bytes);
        }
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
            _messageOf(body) ?? 'Appwrite returned HTTP ${response.statusCode}',
          );
        }
        if (body.trim().isEmpty) {
          return const {};
        }
        final data = jsonDecode(body);
        if (data is! Map) {
          throw ApiError(
            response.statusCode,
            uri.path,
            'unexpected Appwrite reply',
          );
        }
        return Map<String, dynamic>.from(data);
      } on HandshakeException catch (error) {
        if (tls.nextSource()) {
          continue;
        }
        throw ApiError(
          0,
          uri.path,
          'TLS verification failed for the Appwrite endpoint: ${error.message}',
        );
      } on SocketException catch (error) {
        throw ApiError(0, uri.path, error.message);
      } on TimeoutException {
        throw ApiError(0, uri.path, 'the Appwrite request timed out');
      } finally {
        client.close(force: true);
      }
    }
  }

  static List<Map<String, dynamic>> _rowsOf(Map<String, dynamic> data) {
    final chunk = data['rows'] ?? data['documents'];
    if (chunk is! List) {
      return const [];
    }
    return [
      for (final item in chunk)
        if (item is Map) Map<String, dynamic>.from(item),
    ];
  }

  static int _int(Object? value) => value is num ? value.toInt() : 0;

  /// Map one row. Public so the mapping is testable without Appwrite; returns
  /// null (and records a warning) when the row has no token.
  static FleetRow? mapRow(Map<String, dynamic> json, [List<String>? warnings]) {
    final row = FleetRow.fromJson(json);
    if (!row.hasToken) {
      final name = row.login.isEmpty ? row.id : row.login;
      warnings?.add('row $name has no token; skipped');
      return null;
    }
    return row;
  }

  /// Parse a rows page (`{total, rows}`), exposed for tests.
  static FleetSnapshot parsePage(String body) {
    final data = jsonDecode(body);
    if (data is! Map) {
      throw const FormatException('unexpected Appwrite reply');
    }
    final map = Map<String, dynamic>.from(data);
    final rows = <FleetRow>[];
    final warnings = <String>[];
    for (final item in _rowsOf(map)) {
      final row = mapRow(item, warnings);
      if (row != null) {
        rows.add(row);
      }
    }
    return FleetSnapshot(
      rows: rows,
      total: _int(map['total']),
      warnings: warnings,
    );
  }

  static String? _messageOf(String body) {
    try {
      final data = jsonDecode(body);
      if (data is Map && data['message'] != null) {
        return data['message'].toString();
      }
    } on Object {
      return null;
    }
    return null;
  }
}
