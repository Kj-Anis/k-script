/// Realtime frames: parsing what Appwrite pushes, and folding one change into
/// the snapshot the accounts page is showing.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/models/fleet_event.dart';
import 'package:km_app/models/fleet_row.dart';
import 'package:km_app/models/fleet_snapshot.dart';
import 'package:km_app/models/fleet_status.dart';

/// One frame in the shape the server sends (abridged: only the fields KM uses).
String frame(String action, Map<String, dynamic> payload) {
  return jsonEncode({
    'type': 'event',
    'data': {
      'events': [
        'databases.git_token.tables.github_accounts.rows.'
            '${payload['\$id']}.$action',
      ],
      'channels': ['tablesdb.git_token.tables.github_accounts.rows'],
      'timestamp': '2026-12-18T05:00:00.000+00:00',
      'payload': payload,
    },
  });
}

Map<String, dynamic> payload(
  String login, {
  String status = 'inactive',
  String quota = 'yes',
  String claimedBy = '',
  String? claimedAt,
}) {
  return {
    '\$id': login,
    'login': login,
    'token': 'ghp_$login',
    'status': status,
    'quota': quota,
    'claimedBy': claimedBy,
    'claimedAt': ?claimedAt,
  };
}

FleetRow row(String login, {FleetStatus status = FleetStatus.inactive}) =>
    FleetRow(id: login, login: login, token: 'ghp_$login', status: status);

void main() {
  group('fromFrame', () {
    test('reads an update', () {
      final event = FleetEvent.fromFrame(
        frame('update', payload('mapi1', status: 'active', claimedBy: 'PC-A')),
      );

      expect(event, isNotNull);
      expect(event!.kind, FleetEventKind.updated);
      expect(event.id, 'mapi1');
      expect(event.row!.status, FleetStatus.active);
      expect(event.row!.claimedBy, 'PC-A');
    });

    test('reads a create', () {
      final event = FleetEvent.fromFrame(frame('create', payload('new1')));
      expect(event!.kind, FleetEventKind.created);
    });

    test('reads a delete and drops the payload', () {
      final event = FleetEvent.fromFrame(frame('delete', payload('gone')));
      expect(event!.kind, FleetEventKind.deleted);
      expect(event.id, 'gone');
      expect(event.row, isNull);
    });

    test('ignores everything that is not a row event', () {
      expect(
        FleetEvent.fromFrame('{"type":"connected","data":{"user":null}}'),
        isNull,
      );
      expect(
        FleetEvent.fromFrame('{"type":"response","data":{"ok":true}}'),
        isNull,
      );
      expect(FleetEvent.fromFrame('not json'), isNull);
      expect(FleetEvent.fromFrame(''), isNull);
      expect(FleetEvent.fromFrame(null), isNull);
      expect(
        FleetEvent.fromFrame('{"type":"event","data":{"payload":{}}}'),
        isNull,
      );
    });

    test('accepts the legacy collection channel wording', () {
      final raw = jsonEncode({
        'type': 'event',
        'data': {
          'events': ['databases.git_token.collections.github_accounts.'
              'documents.mapi1.update'],
          'payload': payload('mapi1'),
        },
      });
      expect(FleetEvent.fromFrame(raw)!.kind, FleetEventKind.updated);
    });
  });

  group('applyTo', () {
    test('a claim made elsewhere turns a free row busy', () {
      final snapshot = FleetSnapshot(rows: [row('a'), row('b')], total: 2);

      final next = FleetEvent.fromFrame(
        frame('update', payload('a', status: 'active', claimedBy: 'PC-B')),
      )!.applyTo(snapshot);

      expect(next.rows, hasLength(2));
      expect(next.rows.first.status, FleetStatus.active);
      expect(next.rows.first.claimedBy, 'PC-B');
      expect(next.ready.map((item) => item.login), ['b']);
      expect(next.inUse.map((item) => item.login), ['a']);
      expect(next.total, 2);
    });

    test('a row added on another PC appears with the new total', () {
      final snapshot = FleetSnapshot(rows: [row('a')], total: 1);

      final next = FleetEvent.fromFrame(
        frame('create', payload('fresh')),
      )!.applyTo(snapshot);

      expect(next.rows.map((item) => item.login), ['a', 'fresh']);
      expect(next.total, 2);
    });

    test('a delete removes the row and lowers the total', () {
      final snapshot = FleetSnapshot(
        rows: [row('a'), row('b'), row('c')],
        total: 3,
      );

      final next = FleetEvent.fromFrame(
        frame('delete', payload('b')),
      )!.applyTo(snapshot);

      expect(next.rows.map((item) => item.login), ['a', 'c']);
      expect(next.total, 2);
      expect(next.rows.any((item) => item.id == 'b'), isFalse);
    });

    test('a delete for a row that is not on screen changes nothing', () {
      final snapshot = FleetSnapshot(rows: [row('a')], total: 1);
      final next = FleetEvent.fromFrame(
        frame('delete', payload('zzz')),
      )!.applyTo(snapshot);
      expect(identical(next, snapshot), isTrue);
    });

    test('a delete still lowers a total that counted a skipped row', () {
      // `total` is larger than `rows` when the fetch skipped a tokenless row.
      final snapshot = FleetSnapshot(rows: [row('a')], total: 2);
      final next = FleetEvent.fromFrame(
        frame('delete', payload('zzz')),
      )!.applyTo(snapshot);
      expect(next.total, 1);
      expect(next.rows, hasLength(1));
    });

    test('a repeated heartbeat keeps the same snapshot', () {
      final snapshot = FleetSnapshot(
        rows: [row('a'), row('b')],
        total: 2,
      );

      final next = FleetEvent.fromFrame(
        frame('update', payload('a')),
      )!.applyTo(snapshot);

      expect(identical(next, snapshot), isTrue);
    });

    test('a row that lost its token stops being an account', () {
      final snapshot = FleetSnapshot(rows: [row('a'), row('b')], total: 2);
      final withoutToken = payload('a')..['token'] = '';

      final next = FleetEvent.fromFrame(
        frame('update', withoutToken),
      )!.applyTo(snapshot);

      expect(next.rows.map((item) => item.login), ['b']);
      expect(next.total, 1);
    });

    test('warnings and the last error survive a live patch', () {
      const snapshot = FleetSnapshot(
        rows: [],
        total: 0,
        warnings: ['row x has no token; skipped'],
        error: 'HTTP 503',
      );

      final next = FleetEvent.fromFrame(
        frame('create', payload('a')),
      )!.applyTo(snapshot);

      expect(next.warnings.single, contains('has no token'));
      expect(next.error, 'HTTP 503');
      expect(next.total, 1);
    });
  });

  group('FleetRow.sameAs', () {
    test('compares every fleet column', () {
      final now = DateTime.utc(2026, 12, 18, 5);
      final base = FleetRow(
        id: 'a',
        login: 'a',
        token: 't',
        claimedAt: now,
        lastRunAt: now,
        lastResult: 'done',
      );

      expect(base.sameAs(base.copyWith()), isTrue);
      expect(base.sameAs(base.copyWith(claimedBy: 'PC-A')), isFalse);
      expect(base.sameAs(base.copyWith(status: FleetStatus.active)), isFalse);
      expect(base.sameAs(base.copyWith(quotaAvailable: false)), isFalse);
      expect(base.sameAs(base.copyWith(resetAt: now)), isFalse);
      expect(base.sameAs(base.copyWith(lastResult: 'next')), isFalse);
    });
  });
}
