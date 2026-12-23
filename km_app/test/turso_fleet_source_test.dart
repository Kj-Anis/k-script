/// SQL contract of [TursoFleetSource]: server-side UTC time, lazy sweep,
/// atomic claim and schedule guard.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/models/fleet_claim.dart';
import 'package:km_app/models/fleet_row.dart';
import 'package:km_app/models/fleet_status.dart';
import 'package:km_app/models/turso_config.dart';
import 'package:km_app/services/tls_service.dart';
import 'package:km_app/services/turso_fleet_source.dart';

class FakeHrana {
  FakeHrana._(this._server);

  final HttpServer _server;
  final List<({String sql, List<Object?> args})> executes = [];
  bool claimWins = true;
  bool scheduleWins = true;
  bool releaseWins = true;

  static Future<FakeHrana> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakeHrana._(server);
    server.listen(fake._handle);
    return fake;
  }

  int get port => _server.port;

  static Map<String, dynamic> _cell(Object? value) {
    if (value == null) return {'type': 'null'};
    if (value is int) return {'type': 'integer', 'value': '$value'};
    return {'type': 'text', 'value': '$value'};
  }

  static Map<String, dynamic> _executeResult({
    List<String> cols = const [],
    List<Map<String, Object?>> rows = const [],
    int affected = 0,
  }) {
    return {
      'type': 'ok',
      'response': {
        'type': 'execute',
        'result': {
          'cols': [for (final c in cols) {'name': c}],
          'rows': [
            for (final row in rows) [for (final c in cols) _cell(row[c])],
          ],
          'affected_row_count': affected,
          'rows_read': rows.length,
          'rows_written': affected,
        },
      },
    };
  }

  static const _accountCols = [
    'id',
    'login',
    'token',
    'status',
    'quota',
    'claimedBy',
    'lastRunAt',
    'lastResult',
  ];

  static Map<String, Object?> get _account => {
        'id': 'acc1',
        'login': 'acc1',
        'token': 'ghp_test',
        'status': 'inactive',
        'quota': 'yes',
        'claimedBy': '',
        'lastRunAt': null,
        'lastResult': '',
      };

  Future<void> _handle(HttpRequest request) async {
    final text = await utf8.decoder.bind(request).join();
    final payload = Map<String, dynamic>.from(jsonDecode(text) as Map);
    final requests = (payload['requests'] as List).cast<Map>();
    final results = <Map<String, dynamic>>[];
    for (final item in requests) {
      if (item['type'] == 'close') {
        results.add({
          'type': 'ok',
          'response': {'type': 'close'},
        });
        continue;
      }
      final stmt = item['stmt'] as Map;
      final sql = stmt['sql'] as String;
      final rawArgs = (stmt['args'] as List?) ?? const [];
      final args = [
        for (final arg in rawArgs)
          if (arg is Map && arg['type'] == 'null')
            null
          else if (arg is Map && arg['type'] == 'integer')
            int.tryParse('${arg['value']}')
          else if (arg is Map)
            arg['value'],
      ];
      executes.add((sql: sql, args: args));
      final trimmed = sql.trimLeft();
      if (sql.contains("SET status = 'inactive'") &&
          sql.contains('autoReleaseAt <=')) {
        results.add(_executeResult(affected: 2));
      } else if (trimmed.startsWith('UPDATE github_accounts') &&
          sql.contains("SET status = 'active'")) {
        results.add(_executeResult(
          cols: _accountCols,
          rows: claimWins
              ? [
                  {
                    ..._account,
                    'status': 'active',
                    'claimedBy': args[0],
                  },
                ]
              : const [],
        ));
      } else if (sql.contains('SET autoReleaseAt =') &&
          sql.contains('RETURNING id')) {
        results.add(_executeResult(
          cols: const ['id'],
          rows: scheduleWins ? const [{'id': 'acc1'}] : const [],
        ));
      } else if (trimmed.startsWith('UPDATE github_accounts') &&
          sql.contains("status = 'active'") &&
          sql.contains('claimedBy = ?') &&
          sql.contains('lastRunAt = ?')) {
        results.add(_executeResult(
          cols: _accountCols,
          rows: releaseWins
              ? [
                  {
                    ..._account,
                    'status': 'inactive',
                    'claimedBy': '',
                    'lastResult': 'done',
                  },
                ]
              : const [],
        ));
      } else if (trimmed.startsWith('UPDATE github_accounts')) {
        results.add(_executeResult(cols: _accountCols, rows: [_account]));
      } else if (trimmed.startsWith('SELECT')) {
        results.add(_executeResult(cols: _accountCols, rows: [_account]));
      } else {
        results.add(_executeResult());
      }
    }
    request.response.headers.contentType = ContentType.json;
    request.response.write(jsonEncode({'results': results}));
    await request.response.close();
  }

  Future<void> close() => _server.close(force: true);
}

void main() {
  late FakeHrana fake;
  late TursoFleetSource source;

  Future<void> setUpFake() async {
    fake = await FakeHrana.start();
    source = TursoFleetSource(tls: TlsService());
  }

  test('fetch sweeps expired rows before selecting', () async {
    await setUpFake();
    addTearDown(fake.close);
    final cfg = TursoConfig(
      databaseUrl: 'http://127.0.0.1:${fake.port}',
      authToken: 'tok',
    );
    final snapshot = await source.fetch(cfg);
    expect(snapshot.rows.single.login, 'acc1');
    expect(fake.executes, hasLength(2));
    expect(fake.executes[0].sql, contains("SET status = 'inactive'"));
    expect(fake.executes[0].sql, contains('autoReleaseAt <= '));
    expect(fake.executes[0].sql, contains("strftime('%Y-%m-%dT%H:%M:%fZ','now')"));
    expect(fake.executes[1].sql, startsWith('SELECT '));
  });

  test('claimRow uses one conditional update and returns null on loss',
      () async {
    await setUpFake();
    addTearDown(fake.close);
    final cfg = TursoConfig(
      databaseUrl: 'http://127.0.0.1:${fake.port}',
      authToken: 'tok',
    );
    final won = await source.claimRow(cfg, 'acc1', const {}, 'PC-A');
    expect(won?.claimedBy, 'PC-A');
    final sql = fake.executes.single.sql;
    expect(sql, contains("SET status = 'active'"));
    expect(sql, contains("claimedBy = ?"));
    expect(sql, contains("lastRunAt = strftime"));
    expect(sql, contains('RETURNING'));
    expect(sql, contains("status = 'inactive'"));
    expect(sql, contains('autoReleaseAt <= '));
    expect(sql, contains('claimedAt <='));

    fake.claimWins = false;
    expect(await source.claimRow(cfg, 'acc1', const {}, 'PC-B'), isNull);
  });

  test('scheduleAutoRelease guards by machine and claim stamp', () async {
    await setUpFake();
    addTearDown(fake.close);
    final cfg = TursoConfig(
      databaseUrl: 'http://127.0.0.1:${fake.port}',
      authToken: 'tok',
    );
    final row = FleetRow(
      id: 'acc1',
      login: 'acc1',
      token: 'ghp_test',
      claimedBy: 'PC-A',
      lastRunAt: DateTime.utc(2026, 12, 22, 10),
    );
    final claim = FleetClaim(row: row, connection: cfg);
    expect(await source.scheduleAutoRelease(cfg, claim), isTrue);
    final sql = fake.executes.single.sql;
    expect(sql, contains("strftime('%Y-%m-%dT%H:%M:%fZ','now','+70 minutes')"));
    expect(sql, contains("status = 'active'"));
    expect(sql, contains('claimedBy = ?'));
    expect(sql, contains('lastRunAt = ?'));
    expect(fake.executes.single.args, [
      'acc1',
      'PC-A',
      '2026-12-22T10:00:00.000Z',
    ]);

    fake.scheduleWins = false;
    expect(await source.scheduleAutoRelease(cfg, claim), isFalse);
  });

  test('release clears autoReleaseAt and stamps lastRunAt server-side',
      () async {
    await setUpFake();
    addTearDown(fake.close);
    final cfg = TursoConfig(
      databaseUrl: 'http://127.0.0.1:${fake.port}',
      authToken: 'tok',
    );
    await source.updateRow(cfg, 'acc1', {
      'status': 'inactive',
      'quota': 'yes',
      'resetAt': null,
      'claimedBy': '',
      'claimedAt': null,
      'lastRunAt': '2026-01-01T00:00:00.000+00:00',
      'lastResult': 'done',
    });
    final call = fake.executes.single;
    expect(call.sql, contains('"lastRunAt" = strftime'));
    expect(call.sql, contains('"autoReleaseAt" = NULL'));
    expect(call.sql, contains('"updatedAt" = strftime'));
    expect(call.sql, isNot(contains('"lastRunAt" = ?')));
  });

  test('releaseRow only writes while the same owner holds the claim',
      () async {
    await setUpFake();
    addTearDown(fake.close);
    final cfg = TursoConfig(
      databaseUrl: 'http://127.0.0.1:${fake.port}',
      authToken: 'tok',
    );
    const stamp = '2026-12-22T10:00:00.000Z';
    final data = <String, dynamic>{
      'status': 'inactive',
      'quota': 'yes',
      'resetAt': null,
      'claimedBy': '',
      'claimedAt': null,
      'lastRunAt': '2026-01-01T00:00:00.000+00:00',
      'lastResult': 'done',
    };

    final released = await source.releaseRow(
      cfg,
      'acc1',
      data,
      machine: 'PC-A',
      claimStamp: stamp,
    );
    expect(released?.status, FleetStatus.inactive);
    final call = fake.executes.single;
    expect(call.sql, contains("WHERE id = ? AND status = 'active'"));
    expect(call.sql, contains('AND claimedBy = ?'));
    expect(call.sql, contains('AND lastRunAt = ?'));
    expect(call.sql, contains('"autoReleaseAt" = NULL'));
    expect(call.sql, contains('"lastRunAt" = strftime'));
    expect(call.args.sublist(call.args.length - 3), ['acc1', 'PC-A', stamp]);

    fake.releaseWins = false;
    expect(
      await source.releaseRow(
        cfg,
        'acc1',
        data,
        machine: 'PC-A',
        claimStamp: stamp,
      ),
      isNull,
    );
  });
}
