/// The claim write against a stand-in for the Appwrite TablesDB API.
///
/// A real race is impossible to stage in a unit test, but its rule is not: a
/// transaction that stages a row and is beaten to the commit gets `409
/// transaction_conflict`. This server implements exactly that, with a small
/// delay on the stage so both claimants read the same row version.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/core/errors.dart';
import 'package:km_app/models/appwrite_config.dart';
import 'package:km_app/models/fleet_row.dart';
import 'package:km_app/services/appwrite_source.dart';
import 'package:km_app/services/tls_service.dart';

class _Staged {
  _Staged(this.rowId, this.data, this.version);

  final String rowId;
  final Map<String, dynamic> data;
  final int version;
}

/// A single-table Appwrite, as far as the claim path needs.
class TableServer {
  TableServer._(this._server) {
    _server.listen(_handle);
  }

  final HttpServer _server;

  /// Row payloads by id.
  final Map<String, Map<String, dynamic>> rows = {};

  /// Bumped on every committed write; a stale stage loses the commit.
  final Map<String, int> versions = {};

  final Map<String, _Staged> _staged = {};
  final List<String> requests = <String>[];

  int port = 0;
  int _transactions = 0;

  /// Turn off to simulate an older Appwrite without the transactions API.
  bool transactionsEnabled = true;

  /// How long a staged row is held before the response, which is what lets two
  /// claims read the same version.
  Duration stageDelay = const Duration(milliseconds: 80);

  /// Set to fail the next commit with this status.
  int? failNextCommit;

  static Future<TableServer> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final table = TableServer._(server);
    table.port = server.port;
    table.rows['mapi1'] = {
      '\$id': 'mapi1',
      'login': 'mapi1',
      'token': 'ghp_mapi1',
      'status': 'inactive',
      'quota': 'yes',
      'claimedBy': '',
    };
    table.versions['mapi1'] = 0;
    return table;
  }

  AppwriteConfig get config => AppwriteConfig(
    endpoint: 'http://127.0.0.1:$port',
    projectId: 'proj',
    apiKey: 'key',
    databaseId: 'git_token',
    collectionId: 'github_accounts',
  );

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    final body = await utf8.decoder.bind(request).join();
    final segments = request.uri.pathSegments;
    requests.add('${request.method} /${segments.join('/')} $body');
    try {
      await _route(request, segments, body);
    } on Object catch (error) {
      _json(request, 500, {'message': '$error', 'code': 500});
    }
  }

  Future<void> _route(
    HttpRequest request,
    List<String> segments,
    String body,
  ) async {
    final payload = body.trim().isEmpty
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(jsonDecode(body) as Map);

    // POST /v1/tablesdb/transactions
    if (request.method == 'POST' &&
        segments.length == 3 &&
        segments[1] == 'tablesdb' &&
        segments[2] == 'transactions') {
      if (!transactionsEnabled) {
        _json(request, 404, {'message': 'not found', 'code': 404});
        return;
      }
      _transactions += 1;
      _json(request, 201, {'\$id': 'tx$_transactions', 'status': 'pending'});
      return;
    }

    // PATCH /v1/tablesdb/transactions/{id}
    if (request.method == 'PATCH' &&
        segments.length == 4 &&
        segments[2] == 'transactions') {
      final id = segments[3];
      final failure = failNextCommit;
      if (failure != null && payload['commit'] == true) {
        failNextCommit = null;
        _json(request, failure, {'message': 'boom', 'code': failure});
        return;
      }
      if (payload['rollback'] == true) {
        _staged.remove(id);
        _json(request, 200, {'\$id': id, 'status': 'rolled back'});
        return;
      }
      final staged = _staged[id];
      if (staged == null) {
        _json(request, 400, {'message': 'not ready', 'code': 400});
        return;
      }
      if (versions[staged.rowId] != staged.version) {
        _json(request, 409, {
          'message': 'The transaction has a conflict.',
          'code': 409,
          'type': 'transaction_conflict',
        });
        return;
      }
      _staged.remove(id);
      rows[staged.rowId] = {...rows[staged.rowId]!, ...staged.data};
      versions[staged.rowId] = (versions[staged.rowId] ?? 0) + 1;
      _json(request, 200, {'\$id': id, 'status': 'committed'});
      return;
    }

    // /v1/tablesdb/git_token/tables/github_accounts/rows/{id}
    if (segments.length == 7 && segments.last.isNotEmpty) {
      final id = segments.last;
      if (request.method == 'GET') {
        final row = rows[id];
        if (row == null) {
          _json(request, 404, {'message': 'row_not_found', 'code': 404});
          return;
        }
        _json(request, 200, row);
        return;
      }
      if (request.method == 'PATCH') {
        final data = payload['data'];
        if (data is! Map) {
          _json(request, 400, {'message': 'data is required', 'code': 400});
          return;
        }
        final transaction = payload['transactionId']?.toString() ?? '';
        if (transaction.isEmpty) {
          rows[id] = {...rows[id]!, ...Map<String, dynamic>.from(data)};
          versions[id] = (versions[id] ?? 0) + 1;
          _json(request, 200, rows[id]!);
          return;
        }
        _staged[transaction] = _Staged(
          id,
          Map<String, dynamic>.from(data),
          versions[id] ?? 0,
        );
        await Future<void>.delayed(stageDelay);
        _json(request, 200, {...rows[id]!, ...Map<String, dynamic>.from(data)});
        return;
      }
    }

    _json(request, 404, {'message': 'no route', 'code': 404});
  }

  void _json(HttpRequest request, int status, Map<String, dynamic> body) {
    request.response
      ..statusCode = status
      ..headers.contentType = ContentType.json
      ..write(jsonEncode(body));
    unawaited(request.response.close());
  }
}

void main() {
  const login = 'mapi1';
  final now = DateTime.utc(2026, 12, 18, 5);

  Map<String, dynamic> claim(String machine) =>
      FleetRow(id: login, login: login, token: 'ghp_$login')
          .claimPayload(machine, now);

  test('two PCs racing for one row: exactly one claim wins', () async {
    final table = await TableServer.start();
    addTearDown(table.close);
    final source = AppwriteSource(tls: TlsService());

    final results = await Future.wait([
      source.claimRow(table.config, login, claim('PC-A'), 'PC-A'),
      source.claimRow(table.config, login, claim('PC-B'), 'PC-B'),
    ]);

    final won = results.where((row) => row != null).toList();
    final lost = results.where((row) => row == null).toList();
    expect(won, hasLength(1), reason: 'one PC must hold the account');
    expect(lost, hasLength(1), reason: 'the other must be told to move on');

    final winner = won.single!;
    expect(winner.claimedBy, anyOf('PC-A', 'PC-B'));
    expect(winner.status.wire, 'active');
    expect(table.rows[login]!['claimedBy'], winner.claimedBy);
    expect(table.versions[login], 1, reason: 'only one write was applied');

    // The test is only meaningful if both claims read the row before either
    // committed, which is what the delayed stage guarantees.
    final stageIndexes = [
      for (var index = 0; index < table.requests.length; index++)
        if (table.requests[index].contains('"transactionId"')) index,
    ];
    final commitIndex = table.requests.indexWhere(
      (line) => line.contains('"commit":true'),
    );
    expect(stageIndexes, hasLength(2));
    expect(
      stageIndexes.every((index) => index < commitIndex),
      isTrue,
      reason: 'both PCs must stage against the same row version',
    );
    expect(
      table.requests.any((line) => line.contains('"rollback":true')),
      isTrue,
      reason: 'the loser cleans its transaction up',
    );
  });

  test('the claim returns the stored row, not just the payload', () async {
    final table = await TableServer.start();
    addTearDown(table.close);
    final source = AppwriteSource(tls: TlsService());

    final claimed = await source.claimRow(
      table.config,
      login,
      claim('PC-A'),
      'PC-A',
    );

    expect(claimed!.id, login);
    expect(claimed.login, login);
    expect(claimed.token, 'ghp_$login');
    expect(claimed.claimedBy, 'PC-A');
    expect(claimed.claimedAt, now);
    expect(claimed.lastRunAt, now);
  });

  test('a server without transactions falls back to write and read', () async {
    final table = await TableServer.start();
    addTearDown(table.close);
    table.transactionsEnabled = false;
    final source = AppwriteSource(tls: TlsService());

    final claimed = await source.claimRow(
      table.config,
      login,
      claim('PC-A'),
      'PC-A',
    );

    expect(claimed, isNotNull);
    expect(table.rows[login]!['claimedBy'], 'PC-A');
  });

  test('a failed commit throws, and the transaction is rolled back', () async {
    final table = await TableServer.start();
    addTearDown(table.close);
    table.failNextCommit = 500;
    final source = AppwriteSource(tls: TlsService());

    await expectLater(
      source.claimRow(table.config, login, claim('PC-A'), 'PC-A'),
      throwsA(isA<ApiError>().having((e) => e.status, 'status', 500)),
    );
    expect(table.rows[login]!['claimedBy'], isEmpty);
    expect(
      table.requests.any((line) => line.contains('"rollback":true')),
      isTrue,
      reason: 'the losing transaction must not stay pending',
    );
  });
}
