/// The client side of the server-side auto-release: logs in as the fleet user,
/// calls `wallet-actions` (`schedule-fleet-release`) with the claimed rows and
/// retries the login when the session cookie has expired.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/core/errors.dart';
import 'package:km_app/models/appwrite_config.dart';
import 'package:km_app/models/fleet_claim.dart';
import 'package:km_app/models/fleet_row.dart';
import 'package:km_app/services/fleet_release_scheduler.dart';
import 'package:km_app/services/tls_service.dart';

class FakeAppwrite {
  FakeAppwrite._(this._server);

  final HttpServer _server;
  int logins = 0;
  int executions = 0;
  bool expireFirstExecution = false;
  bool forbidden = false;
  final List<String> cookies = <String>[];
  final List<Map<String, dynamic>> calls = <Map<String, dynamic>>[];

  static Future<FakeAppwrite> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final fake = FakeAppwrite._(server);
    server.listen(fake._handle);
    return fake;
  }

  AppwriteConfig get config => AppwriteConfig(
    endpoint: 'http://127.0.0.1:${_server.port}',
    projectId: 'proj',
    apiKey: 'unused',
    databaseId: 'git_token',
    collectionId: 'github_accounts',
  );

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    final raw = await utf8.decoder.bind(request).join();
    final path = request.uri.path;
    if (request.method == 'POST' && path == '/v1/account/sessions/email') {
      logins += 1;
      request.response
        ..statusCode = 201
        ..headers.add(
          'set-cookie',
          'a_session_proj=session$logins; path=/; HttpOnly',
        )
        ..headers.contentType = ContentType.json
        ..write('{"userId":"km-fleet-2"}');
      await request.response.close();
      return;
    }
    if (request.method == 'POST' &&
        path == '/v1/functions/wallet-actions/executions') {
      executions += 1;
      cookies.add(request.headers.value('cookie') ?? '');
      final outer = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      final inner = Map<String, dynamic>.from(
        jsonDecode(outer['body'] as String) as Map,
      );
      calls.add(inner);
      if (expireFirstExecution && executions == 1) {
        request.response
          ..statusCode = 401
          ..headers.contentType = ContentType.json
          ..write('{"message":"session expired","code":401}');
        await request.response.close();
        return;
      }
      if (forbidden) {
        request.response
          ..statusCode = 201
          ..headers.contentType = ContentType.json
          ..write(
            jsonEncode({
              'status': 'completed',
              'responseStatusCode': 403,
              'responseBody': jsonEncode({
                'ok': false,
                'error': 'Not allowed.',
              }),
            }),
          );
        await request.response.close();
        return;
      }
      request.response
        ..statusCode = 201
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode({
            'status': 'completed',
            'responseStatusCode': 200,
            'responseBody': jsonEncode({
              'ok': true,
              'executionId': 'exec-1',
              'scheduledAt': '2026-12-19T05:10:00.000Z',
              'rows': (inner['rows'] as List).length,
            }),
          }),
        );
      await request.response.close();
      return;
    }
    request.response.statusCode = 404;
    await request.response.close();
  }
}

FleetClaim claim(String login, DateTime at) => FleetClaim(
  row: FleetRow(
    id: login,
    login: login,
    token: 'ghp_$login',
    lastRunAt: at,
    claimedAt: at,
  ),
);

void main() {
  late FakeAppwrite fake;
  late FleetReleaseScheduler scheduler;

  setUp(() async {
    fake = await FakeAppwrite.start();
    scheduler = FleetReleaseScheduler(tls: TlsService());
  });

  tearDown(() => fake.close());

  test('logs in as the fleet user and queues the 70 minute release', () async {
    final at = DateTime.utc(2026, 12, 19, 3, 0, 0);
    final entered = DateTime.utc(2026, 12, 19, 3, 5, 0);
    final result = await scheduler.scheduleRelease(
      fake.config,
      email: 'km-fleet-2@example.com',
      password: 'secret',
      machine: 'kj-anis',
      claims: [claim('a', at), claim('b', at)],
      startedAt: {'a': entered},
    );

    expect(fake.logins, 1);
    expect(fake.executions, 1);
    expect(fake.cookies.single, 'a_session_proj=session1');
    final call = fake.calls.single;
    expect(call['action'], 'schedule-fleet-release');
    expect(call['machine'], 'kj-anis');
    expect(call['delayMinutes'], 70);
    final rows = call['rows'] as List;
    expect(rows, hasLength(2));
    expect(rows.first['id'], 'a');
    expect(rows.first['claimStamp'], '2026-12-19T03:00:00.000+00:00');
    expect(rows.first['startedAt'], '2026-12-19T03:05:00.000+00:00');
    expect(rows[1]['id'], 'b');
    expect(rows[1]['claimStamp'], '2026-12-19T03:00:00.000+00:00');
    expect(
      rows[1]['startedAt'],
      '2026-12-19T03:00:00.000+00:00',
      reason: 'no entered time yet: falls back to the claim stamp',
    );
    expect(result['ok'], isTrue);
    expect(result['scheduledAt'], '2026-12-19T05:10:00.000Z');
  });

  test('logs in again when the session cookie expired', () async {
    fake.expireFirstExecution = true;
    final result = await scheduler.scheduleRelease(
      fake.config,
      email: 'km-fleet-2@example.com',
      password: 'secret',
      machine: 'kj-anis',
      claims: [claim('a', DateTime.utc(2026, 12, 19, 3))],
    );

    expect(result['ok'], isTrue);
    expect(fake.logins, 2);
    expect(fake.executions, 2);
    expect(fake.cookies, [
      'a_session_proj=session1',
      'a_session_proj=session2',
    ]);
  });

  test('reuses the cached session between batches', () async {
    final at = DateTime.utc(2026, 12, 19, 3);
    for (var i = 0; i < 2; i++) {
      await scheduler.scheduleRelease(
        fake.config,
        email: 'km-fleet-2@example.com',
        password: 'secret',
        machine: 'kj-anis',
        claims: [claim('a$i', at)],
      );
    }
    expect(fake.logins, 1);
    expect(fake.executions, 2);
  });

  test('surfaces the function error', () async {
    fake.forbidden = true;
    await expectLater(
      scheduler.scheduleRelease(
        fake.config,
        email: 'km-fleet-2@example.com',
        password: 'secret',
        machine: 'kj-anis',
        claims: [claim('a', DateTime.utc(2026, 12, 19, 3))],
      ),
      throwsA(
        isA<ApiError>()
            .having((e) => e.status, 'status', 403)
            .having((e) => e.message, 'message', contains('Not allowed')),
      ),
    );
  });

  test('does nothing for an empty batch', () async {
    final result = await scheduler.scheduleRelease(
      fake.config,
      email: 'km-fleet-2@example.com',
      password: 'secret',
      machine: 'kj-anis',
      claims: const [],
    );
    expect(result['ok'], isTrue);
    expect(fake.logins, 0);
    expect(fake.executions, 0);
  });
}
