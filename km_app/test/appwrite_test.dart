/// Appwrite: URL building, validation and the row-to-account mapping.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/models/appwrite_config.dart';
import 'package:km_app/models/fleet_row.dart';
import 'package:km_app/models/fleet_status.dart';
import 'package:km_app/services/appwrite_source.dart';

/// The `queries[]` values of a built path, decoded back to objects.
List<Map<String, dynamic>> queriesOf(String path) {
  final query = path.split('?').last;
  return [
    for (final pair in query.split('&'))
      if (pair.isNotEmpty)
        Map<String, dynamic>.from(
          jsonDecode(Uri.decodeComponent(pair.split('=').last)) as Map,
        ),
  ];
}

void main() {
  const config = AppwriteConfig(
    endpoint: 'https://cloud.appwrite.io/v1',
    projectId: 'proj',
    apiKey: 'standard_key',
    databaseId: 'main',
    collectionId: 'github_accounts',
    pageSize: 50,
  );

  group('config', () {
    test('normalizes the endpoint once', () {
      expect(config.normalizedEndpoint, 'https://cloud.appwrite.io/v1');
      expect(
        config.copyWith(endpoint: 'https://my.appwrite.io/').normalizedEndpoint,
        'https://my.appwrite.io/v1',
      );
      expect(
        config.copyWith(endpoint: 'http://localhost/v1').normalizedEndpoint,
        'http://localhost/v1',
      );
    });

    test('builds a TablesDB rows path, not the legacy documents path', () {
      final path = config.rowsPath(offset: 100, status: 'inactive');
      expect(path, startsWith('/tablesdb/main/tables/github_accounts/rows?'));
      expect(path, isNot(contains('/collections/')));
      expect(path, isNot(contains('/documents')));

      final queries = queriesOf(path);
      expect(queries[0], {
        'method': 'limit',
        'values': [50],
      });
      expect(queries[1], {
        'method': 'offset',
        'values': [100],
      });
      expect(queries[2], {
        'method': 'equal',
        'attribute': 'status',
        'values': ['inactive'],
      });
      // The server ignores the legacy `limit(...)` string form; make sure the
      // path never falls back to it.
      expect(path, isNot(contains('limit(')));
    });

    test('clamps the page size to what Appwrite accepts', () {
      final path = config.copyWith(pageSize: 500).rowsPath();
      expect(queriesOf(path).first['values'], [100]);
    });

    test('builds a single row path', () {
      expect(
        config.rowPath('mapi299'),
        '/tablesdb/main/tables/github_accounts/rows/mapi299',
      );
      expect(
        config.copyWith(collectionId: 'a b').rowPath('x/y'),
        '/tablesdb/main/tables/a%20b/rows/x%2Fy',
      );
    });

    test('validate names the first missing field', () {
      expect(const AppwriteConfig().validate(), isNotEmpty);
      expect(config.validate(), isEmpty);
      expect(
        config.copyWith(pageSize: 0).validate(),
        contains('the page size must be between 1 and 100'),
      );
      expect(
        config.copyWith(endpoint: 'not a url').validate(),
        contains('the Appwrite endpoint must be an absolute URL'),
      );
    });

    test('round-trips through JSON including the fallback connection', () {
      final withFallback = config.copyWith(
        fallback: config.copyWith(
          projectId: 'proj-backup',
          apiKey: 'standard_backup',
        ),
      );
      final restored = AppwriteConfig.fromJson(withFallback.toJson());
      expect(restored.endpoint, config.endpoint);
      expect(restored.projectId, 'proj');
      expect(restored.apiKey, 'standard_key');
      expect(restored.pageSize, 50);
      expect(restored.collectionId, 'github_accounts');
      expect(restored.hasUsableFallback, isTrue);
      expect(restored.fallback?.projectId, 'proj-backup');
      expect(restored.fallback?.apiKey, 'standard_backup');
      expect(restored.fallback?.databaseId, 'main');
      expect(restored.sameAs(withFallback), isTrue);
    });

    test('detaches and clears the fallback chain', () {
      final withFallback = config.copyWith(
        fallback: config.copyWith(projectId: 'proj-backup'),
      );
      final detached = withFallback.detached();
      expect(detached.fallback, isNull);
      expect(detached.projectId, 'proj');
      expect(detached.sameAs(config), isTrue);
      expect(withFallback.copyWith(fallback: null).hasUsableFallback, isFalse);
    });

    test('walks a nested fallback chain in try order', () {
      final third = config.copyWith(projectId: 'proj-3', apiKey: 'k3');
      final second = config.copyWith(
        projectId: 'proj-2',
        apiKey: 'k2',
        fallback: third,
      );
      final chained = config.copyWith(fallback: second);

      expect(
        chained.fallbackChain.map((item) => item.projectId),
        ['proj-2', 'proj-3'],
      );
      expect(
        chained.usableFallbacks.map((item) => item.projectId),
        ['proj-2', 'proj-3'],
      );
      expect(chained.usableFallbacks.every((item) => item.fallback == null), isTrue);
      expect(chained.fallbackProjectLabel, ' → proj-2 → proj-3');
      expect(chained.copyWith(fallback: second).sameAs(chained), isTrue);
      expect(
        AppwriteConfig.fromJson(chained.toJson())
            .usableFallbacks
            .map((item) => item.projectId),
        ['proj-2', 'proj-3'],
      );
    });

    test('a partial fallback fails validation', () {
      final broken = config.copyWith(
        fallback: const AppwriteConfig(projectId: 'proj-backup'),
      );
      expect(
        broken.validate(),
        contains('fallback: the Appwrite API key is missing'),
      );
    });
  });

  group('rows', () {
    test('maps every fleet column', () {
      final row = FleetRow.fromJson({
        '\$id': 'mapi299',
        'login': 'mapi299',
        'token': 'ghp_abc',
        'status': 'active',
        'quota': 'no',
        'resetAt': '2027-01-01T00:00:00.000+00:00',
        'claimedBy': 'DESKTOP-1',
        'claimedAt': '2026-12-18T04:00:00.000+00:00',
        'lastRunAt': '2026-12-17T22:00:00.000+00:00',
        'lastResult': 'done',
      });

      expect(row.id, 'mapi299');
      expect(row.login, 'mapi299');
      expect(row.token, 'ghp_abc');
      expect(row.status, FleetStatus.active);
      expect(row.quotaAvailable, isFalse);
      expect(row.resetAt, DateTime.utc(2027, 1, 1));
      expect(row.claimedBy, 'DESKTOP-1');
      expect(row.claimedAt, DateTime.utc(2026, 12, 18, 4));
      expect(row.lastRunAt, DateTime.utc(2026, 12, 17, 22));
      expect(row.lastResult, 'done');
    });

    test('defaults to free and in quota', () {
      final row = FleetRow.fromJson({'\$id': 'a', 'token': 't'});
      expect(row.status, FleetStatus.inactive);
      expect(row.quotaAvailable, isTrue);
      expect(row.claimedBy, isEmpty);
      expect(row.resetAt, isNull);
    });

    test('an unknown status counts as free, never as parked', () {
      expect(FleetStatus.parse('weird'), FleetStatus.inactive);
      expect(FleetStatus.parse('ACTIVE'), FleetStatus.active);
      expect(FleetStatus.parse('suspend'), FleetStatus.suspended);
    });

    test('a row without a token is skipped with a warning', () {
      final warnings = <String>[];
      final row = AppwriteSource.mapRow({
        '\$id': 'mapi9',
        'login': 'mapi9',
      }, warnings);

      expect(row, isNull);
      expect(warnings.single, contains('has no token'));
    });

    test('toAccount falls back to the row id as the key', () {
      const row = FleetRow(id: 'row1', login: '', token: 'ghp_abc');
      final account = row.toAccount();
      expect(account.key, 'row1');
      expect(account.token, 'ghp_abc');
    });

    test('parsePage reads rows, keeps total and skips junk', () {
      final page = AppwriteSource.parsePage(
        '{"total": 3, "rows": ['
        '{"\$id": "a", "token": "t1"},'
        '"junk",'
        '{"\$id": "b", "token": "t2"}]}',
      );

      expect(page.total, 3);
      expect(page.rows, hasLength(2));
      expect(page.rows[1].id, 'b');
      expect(() => AppwriteSource.parsePage('[]'), throwsFormatException);
    });

    test('claim and release payloads match the table columns', () {
      const row = FleetRow(id: 'a', login: 'mapi1', token: 't');
      final now = DateTime.utc(2026, 12, 18, 6);

      expect(row.claimPayload('DESKTOP-1', now), {
        'status': 'active',
        'claimedBy': 'DESKTOP-1',
        'claimedAt': '2026-12-18T06:00:00.000+00:00',
        'lastRunAt': '2026-12-18T06:00:00.000+00:00',
      });

      final released = row.releasePayload(
        now: now,
        status: FleetStatus.inactive,
        quotaAvailable: false,
        resetAt: DateTime.utc(2027, 1, 1),
        result: 'no quota',
      );
      expect(released['status'], 'inactive');
      expect(released['quota'], 'no');
      expect(released['resetAt'], '2027-01-01T00:00:00.000+00:00');
      expect(released['claimedBy'], '');
      expect(released['claimedAt'], isNull);
    });

    test('create fills the columns the table requires', () {
      const row = FleetRow(id: '', login: 'mapi1', token: 't');
      final data = row.createPayload(DateTime.utc(2026, 12, 18));
      expect(data['login'], 'mapi1');
      expect(data['userId'], 'mapi1');
      expect(data['status'], 'inactive');
      expect(data['quota'], 'yes');
      expect(data['firstVerifiedAt'], isNotNull);
      expect(data['lastVerifiedAt'], isNotNull);
    });

    test('a claim older than the window is stale', () {
      final now = DateTime.utc(2026, 12, 18, 12);
      final stale = FleetRow(
        id: 'a',
        login: 'mapi1',
        token: 't',
        status: FleetStatus.active,
        claimedBy: 'gone',
        claimedAt: now.subtract(const Duration(hours: 5)),
      );
      final fresh = stale.copyWith(
        claimedAt: now.subtract(const Duration(hours: 1)),
      );

      expect(stale.isStale(now, const Duration(hours: 4)), isTrue);
      expect(fresh.isStale(now, const Duration(hours: 4)), isFalse);
    });
  });

  group('realtime', () {
    test('builds the WebSocket url the SDK builds', () {
      expect(
        config.realtimeUri.toString(),
        'wss://cloud.appwrite.io/v1/realtime?project=proj',
      );
      expect(
        config.copyWith(endpoint: 'http://localhost:8080').realtimeUri
            .toString(),
        'ws://localhost:8080/v1/realtime?project=proj',
      );
    });

    test('listens on the whole table, not one row', () {
      expect(
        config.realtimeChannel,
        'tablesdb.main.tables.github_accounts.rows',
      );
    });

    test('builds the transaction paths the claim uses', () {
      expect(config.transactionsPath, '/tablesdb/transactions');
      expect(config.transactionPath('tx1'), '/tablesdb/transactions/tx1');
    });
  });
}
