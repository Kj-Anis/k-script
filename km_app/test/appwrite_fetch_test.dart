/// Paging and claiming hit Appwrite concurrently: rows over several pages are
/// read in parallel, and claim transactions run through a bounded pool.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/models/appwrite_config.dart';
import 'package:km_app/services/appwrite_source.dart';
import 'package:km_app/services/tls_service.dart';

class PagedServer {
  PagedServer._(this._server, this.rows);

  final HttpServer _server;
  final int rows;
  int active = 0;
  int peak = 0;
  int requests = 0;

  static Future<PagedServer> start(int rows) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final paged = PagedServer._(server, rows);
    server.listen(paged._handle);
    return paged;
  }

  AppwriteConfig get config => AppwriteConfig(
    endpoint: 'http://127.0.0.1:${_server.port}',
    projectId: 'proj',
    apiKey: 'key',
    databaseId: 'main',
    collectionId: 'github_accounts',
    pageSize: 100,
  );

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    requests += 1;
    active += 1;
    if (active > peak) {
      peak = active;
    }
    try {
      await Future<void>.delayed(const Duration(milliseconds: 40));
      var offset = 0;
      var limit = 100;
      for (final raw in request.uri.queryParametersAll['queries[]'] ?? []) {
        final query = jsonDecode(raw) as Map;
        if (query['method'] == 'limit') {
          limit = (query['values'] as List).first as int;
        } else if (query['method'] == 'offset') {
          offset = (query['values'] as List).first as int;
        }
      }
      final end = (offset + limit) > rows ? rows : offset + limit;
      final list = <Map<String, dynamic>>[
        for (var i = offset; i < end; i++)
          {
            '\$id': 'row$i',
            'login': 'row$i',
            'token': 'ghp_row$i',
            'status': 'inactive',
            'quota': 'yes',
          },
      ];
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType.json
        ..write(jsonEncode({'total': rows, 'rows': list}));
      await request.response.close();
    } finally {
      active -= 1;
    }
  }
}

void main() {
  test('fetch reads later pages in parallel', () async {
    final server = await PagedServer.start(250);
    addTearDown(server.close);
    final source = AppwriteSource(tls: TlsService());

    final snapshot = await source.fetch(server.config);

    expect(snapshot.total, 250);
    expect(snapshot.rows, hasLength(250));
    expect(snapshot.rows.first.id, 'row0');
    expect(snapshot.rows.last.id, 'row249');
    expect(snapshot.rows.map((row) => row.id).toSet(), hasLength(250));
    expect(server.requests, 3);
    expect(server.peak, greaterThan(1), reason: 'pages 2 and 3 overlapped');
  });

  test('fetch keeps a short table to one request', () async {
    final server = await PagedServer.start(40);
    addTearDown(server.close);
    final source = AppwriteSource(tls: TlsService());

    final snapshot = await source.fetch(server.config);

    expect(snapshot.rows, hasLength(40));
    expect(server.requests, 1);
  });
}
