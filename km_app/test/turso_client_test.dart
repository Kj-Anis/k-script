/// The direct Turso client speaks the Hrana HTTP pipeline: args are typed on
/// the way out, cells are decoded on the way back, transactions are wrapped and
/// pipeline errors become ApiError with the server message.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/core/errors.dart';
import 'package:km_app/services/tls_service.dart';
import 'package:km_app/services/turso_client.dart';

class FakeTurso {
  FakeTurso._(this._server);

  final HttpServer _server;
  final List<Map<String, dynamic>> requests = <Map<String, dynamic>>[];
  Map<String, dynamic> Function(Map<String, dynamic> request)? reply;

  int get port => _server.port;

  static Future<FakeTurso> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakeTurso._(server);
    server.listen(fake._handle);
    return fake;
  }

  Future<void> _handle(HttpRequest request) async {
    final body = await utf8.decoder.bind(request).join();
    final payload = Map<String, dynamic>.from(jsonDecode(body) as Map);
    requests.add(payload);
    final incoming = (payload['requests'] as List).cast<Map>();
    final handler = reply;
    if (handler != null) {
      final custom = handler(payload);
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(custom));
      await request.response.close();
      return;
    }
    final results = <Map<String, dynamic>>[];
    for (final item in incoming) {
      if (item['type'] == 'close') continue;
      final stmt = item['stmt'] as Map?;
      final sql = stmt?['sql']?.toString() ?? '';
      final wantRows = stmt?['want_rows'] != false;
      if (sql.startsWith('SELECT')) {
        results.add({
          'type': 'ok',
          'response': {
            'type': 'execute',
            'result': {
              'cols': [
                {'name': 'id'},
                {'name': 'count'},
              ],
              'rows': [
                [
                  {'type': 'text', 'value': 'row-1'},
                  {'type': 'integer', 'value': '3'},
                ],
                [
                  {'type': 'text', 'value': 'row-2'},
                  {'type': 'null'},
                ],
              ],
              'affected_row_count': 0,
              'rows_read': 2,
              'rows_written': 0,
            },
          },
        });
      } else {
        results.add({
          'type': 'ok',
          'response': {
            'type': 'execute',
            'result': {
              'cols': wantRows ? [] : null,
              'rows': wantRows ? [] : null,
              'affected_row_count': 1,
              'rows_read': 0,
              'rows_written': 1,
            },
          },
        });
      }
    }
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode({'results': results}));
    await request.response.close();
  }

  Future<void> close() => _server.close(force: true);
}

void main() {
  test('query sends typed args and decodes rows', () async {
    final fake = await FakeTurso.start();
    addTearDown(fake.close);
    final client = TursoClient(
      databaseUrl: 'libsql://db.example.turso.io',
      authToken: 'secret-token',
      tls: TlsService(),
    );
    // Point the client at the local server by overriding its public URL through
    // a libsql-style URL is not possible on loopback, so use the HTTP form.
    final local = TursoClient(
      databaseUrl: 'http://127.0.0.1:${fake.port}',
      authToken: 'secret-token',
      tls: TlsService(),
    );
    expect(client.databaseUrl, 'https://db.example.turso.io');

    final rows = await local.query(
      'SELECT id, count FROM t WHERE id = ? AND n = ?',
      args: ['row-1', 3],
    );
    expect(rows, [
      {'id': 'row-1', 'count': 3},
      {'id': 'row-2', 'count': null},
    ]);
    final request = fake.requests.single;
    final stmt = (request['requests'] as List).first['stmt'] as Map;
    expect(stmt['sql'], contains('SELECT'));
    expect(stmt['args'], [
      {'type': 'text', 'value': 'row-1'},
      {'type': 'integer', 'value': '3'},
    ]);
  });

  test('transaction wraps BEGIN IMMEDIATE and COMMIT', () async {
    final fake = await FakeTurso.start();
    addTearDown(fake.close);
    final client = TursoClient(
      databaseUrl: 'http://127.0.0.1:${fake.port}',
      authToken: 'secret-token',
      tls: TlsService(),
    );

    final results = await client.batch(
      const [
        TursoStatement('UPDATE a SET x = 1', wantRows: false),
        TursoStatement('UPDATE b SET y = 2', wantRows: false),
      ],
      transaction: true,
    );
    expect(results.map((r) => r.affected), [1, 1]);
    final sqls = (fake.requests.single['requests'] as List)
        .where((r) => r['type'] == 'execute')
        .map((r) => r['stmt']['sql'])
        .toList();
    expect(sqls, [
      'BEGIN IMMEDIATE',
      'UPDATE a SET x = 1',
      'UPDATE b SET y = 2',
      'COMMIT',
    ]);
  });

  test('pipeline error becomes ApiError with the server message', () async {
    final fake = await FakeTurso.start();
    addTearDown(fake.close);
    fake.reply = (_) => {
          'results': [
            {
              'type': 'error',
              'error': {'message': 'no such table: missing'},
            },
            {'type': 'ok', 'response': {'type': 'close'}},
          ],
        };
    final client = TursoClient(
      databaseUrl: 'http://127.0.0.1:${fake.port}',
      authToken: 'secret-token',
      tls: TlsService(),
    );
    await expectLater(
      client.execute('SELECT * FROM missing'),
      throwsA(
        isA<ApiError>().having(
          (e) => e.message,
          'message',
          contains('no such table'),
        ),
      ),
    );
  });
}
