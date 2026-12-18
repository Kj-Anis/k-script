/// The Realtime subscription: the handshake, the subscribe frame, forwarded
/// row events, reconnects and the session cookie.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/models/appwrite_config.dart';
import 'package:km_app/models/fleet_event.dart';
import 'package:km_app/services/appwrite_session.dart';
import 'package:km_app/services/fleet_realtime.dart';
import 'package:km_app/services/tls_service.dart';

const config = AppwriteConfig(
  endpoint: 'https://sgp.cloud.appwrite.io/v1',
  projectId: '6b2030de001765bca40e',
  apiKey: 'key',
  databaseId: 'git_token',
  collectionId: 'github_accounts',
);

/// A socket the test drives: it records what KM sent and lets the test push
/// frames back.
class FakeSocket implements RealtimeSocket {
  final StreamController<String> _in = StreamController<String>();
  final List<String> sent = <String>[];
  bool closed = false;

  @override
  Stream<String> get messages => _in.stream;

  @override
  void send(String frame) => sent.add(frame);

  @override
  Future<void> close() async {
    closed = true;
    if (!_in.isClosed) {
      await _in.close();
    }
  }

  void push(Object? frame) {
    if (!_in.isClosed) {
      _in.add(frame is String ? frame : jsonEncode(frame));
    }
  }

  /// Drop the connection the way a network failure does.
  Future<void> drop() async {
    if (!_in.isClosed) {
      await _in.close();
    }
  }
}

class FakeSession implements AppwriteSession {
  FakeSession({this.cookie = 'a_session_6b2030de001765bca40e=abc'});

  String? cookie;
  int logins = 0;
  Object? failure;

  @override
  final TlsService tls = TlsService();

  @override
  Future<String?> login(
    AppwriteConfig config, {
    required String email,
    required String password,
  }) async {
    logins += 1;
    final error = failure;
    if (error != null) {
      throw error;
    }
    return cookie;
  }
}

/// Poll until [check] passes, so the test waits for the loop instead of
/// guessing how many event-loop turns it needs.
Future<void> waitFor(
  bool Function() check, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!check()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('timed out waiting for the condition');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

Map<String, dynamic> connectedFrame(Object? user) => {
  'type': 'connected',
  'data': {'user': user},
};

Map<String, dynamic> eventFrame(String action, String login) => {
  'type': 'event',
  'data': {
    'events': [
      'databases.git_token.tables.github_accounts.rows.$login.$action',
    ],
    'channels': ['tablesdb.git_token.tables.github_accounts.rows'],
    'payload': {
      '\$id': login,
      'login': login,
      'token': 'ghp_$login',
      'status': 'active',
      'quota': 'yes',
      'claimedBy': 'PC-B',
    },
  },
};

void main() {
  group('FleetRealtime', () {
    test('subscribes on connect and forwards row events', () async {
      final sockets = <FakeSocket>[];
      final headers = <Map<String, String>>[];
      final session = FakeSession();
      final log = <String>[];
      final realtime = FleetRealtime(
        config: config,
        session: session,
        email: 'km-fleet@example.com',
        password: 'secret',
        log: log.add,
        retryDelay: const Duration(milliseconds: 5),
        connector: (uri, header) async {
          expect(
            uri.toString(),
            'wss://sgp.cloud.appwrite.io/v1/realtime?project='
            '6b2030de001765bca40e',
          );
          headers.add(header);
          final socket = FakeSocket();
          sockets.add(socket);
          return socket;
        },
      );

      final events = <FleetEvent>[];
      final subscription = realtime.events.listen(events.add);
      realtime.start();

      await waitFor(() => sockets.isNotEmpty);
      expect(headers.single['cookie'], 'a_session_6b2030de001765bca40e=abc');
      expect(session.logins, 1);

      sockets.single.push(connectedFrame({r'$id': 'km-fleet'}));
      await waitFor(() => sockets.single.sent.isNotEmpty);

      final subscribe = jsonDecode(sockets.single.sent.single) as Map;
      expect(subscribe['type'], 'subscribe');
      final data = (subscribe['data'] as List).single as Map;
      expect(data['subscriptionId'], 'fleet-rows');
      expect(data['channels'], ['tablesdb.git_token.tables.github_accounts.rows']);
      expect(data['queries'], isEmpty);
      expect(realtime.connected, isTrue);

      sockets.single.push(eventFrame('update', 'mapi1'));
      await waitFor(() => events.isNotEmpty);
      expect(events.single.kind, FleetEventKind.updated);
      expect(events.single.id, 'mapi1');
      expect(events.single.row!.claimedBy, 'PC-B');

      await subscription.cancel();
      await realtime.stop();
      expect(realtime.connected, isFalse);
      expect(sockets.single.closed, isTrue);
      expect(log.any((line) => line.contains('subscribed')), isTrue);
    });

    test('reconnects after the socket drops', () async {
      final sockets = <FakeSocket>[];
      final session = FakeSession();
      final realtime = FleetRealtime(
        config: config,
        session: session,
        email: 'km-fleet@example.com',
        password: 'secret',
        log: (_) {},
        retryDelay: const Duration(milliseconds: 5),
        connector: (uri, header) async {
          final socket = FakeSocket();
          sockets.add(socket);
          return socket;
        },
      );

      final events = <FleetEvent>[];
      final subscription = realtime.events.listen(events.add);
      realtime.start();

      await waitFor(() => sockets.length == 1);
      sockets.first.push(connectedFrame({r'$id': 'km-fleet'}));
      await waitFor(() => sockets.first.sent.isNotEmpty);

      await sockets.first.drop();
      await waitFor(() => sockets.length == 2);
      expect(session.logins, 2);

      sockets[1].push(connectedFrame({r'$id': 'km-fleet'}));
      await waitFor(() => sockets[1].sent.isNotEmpty);
      sockets[1].push(eventFrame('create', 'mapi2'));
      await waitFor(() => events.isNotEmpty);
      expect(events.single.kind, FleetEventKind.created);

      await subscription.cancel();
      await realtime.stop();
    });

    test('a rejected login does not open a socket', () async {
      final sockets = <FakeSocket>[];
      final session = FakeSession(cookie: null);
      final log = <String>[];
      final realtime = FleetRealtime(
        config: config,
        session: session,
        email: 'km-fleet@example.com',
        password: 'wrong',
        log: log.add,
        retryDelay: const Duration(milliseconds: 5),
        connector: (uri, header) async {
          final socket = FakeSocket();
          sockets.add(socket);
          return socket;
        },
      );

      realtime.start();
      await waitFor(() => session.logins >= 1);
      expect(sockets, isEmpty);
      expect(log.any((line) => line.contains('rejected')), isTrue);

      await realtime.stop();
    });

    test('stop closes the connection and ends the stream', () async {
      final sockets = <FakeSocket>[];
      final realtime = FleetRealtime(
        config: config,
        session: FakeSession(),
        email: 'km-fleet@example.com',
        password: 'secret',
        log: (_) {},
        retryDelay: const Duration(milliseconds: 5),
        connector: (uri, header) async {
          final socket = FakeSocket();
          sockets.add(socket);
          return socket;
        },
      );

      var closed = false;
      final subscription = realtime.events.listen(
        (_) {},
        onDone: () => closed = true,
      );
      realtime.start();
      await waitFor(() => sockets.isNotEmpty);

      await realtime.stop();
      await waitFor(() => closed);
      expect(sockets.single.closed, isTrue);
      await subscription.cancel();
    });

    test('reports the connection state once per change', () async {
      final sockets = <FakeSocket>[];
      final states = <bool>[];
      final realtime = FleetRealtime(
        config: config,
        session: FakeSession(),
        email: 'km-fleet@example.com',
        password: 'secret',
        log: (_) {},
        retryDelay: const Duration(milliseconds: 5),
        onState: states.add,
        connector: (uri, header) async {
          final socket = FakeSocket();
          sockets.add(socket);
          return socket;
        },
      );

      realtime.start();
      await waitFor(() => sockets.isNotEmpty);
      sockets.single.push(connectedFrame({r'$id': 'km-fleet'}));
      await waitFor(() => states.isNotEmpty);
      expect(states, [true]);

      await sockets.single.drop();
      await waitFor(() => states.length == 2);
      expect(states, [true, false]);

      await realtime.stop();
    });
  });

  group('AppwriteSession.sessionCookie', () {
    test('prefers the project cookie over the legacy twin', () {
      final headers = [
        'a_session_6b2030de001765bca40e_legacy=old; expires=Sat, '
            '18-Dec-2027 04:21:34 GMT; Max-Age=31536000; path=/; secure',
        'a_session_6b2030de001765bca40e=new; expires=Sat, '
            '18-Dec-2027 04:21:34 GMT; Max-Age=31536000; path=/; secure; '
            'HttpOnly',
      ];

      expect(
        AppwriteSession.sessionCookie(headers, '6b2030de001765bca40e'),
        'a_session_6b2030de001765bca40e=new',
      );
    });

    test('reads two cookies crammed into one header', () {
      final headers = [
        'a_session_proj_legacy=old; path=/, a_session_proj=fresh; path=/',
      ];

      expect(
        AppwriteSession.sessionCookie(headers, 'proj'),
        'a_session_proj=fresh',
      );
    });

    test('falls back to the legacy cookie and ignores other projects', () {
      expect(
        AppwriteSession.sessionCookie(
          ['a_session_proj_legacy=only; path=/'],
          'proj',
        ),
        'a_session_proj_legacy=only',
      );
      expect(
        AppwriteSession.sessionCookie(['a_session_other=x; path=/'], 'proj'),
        isNull,
      );
      expect(AppwriteSession.sessionCookie(null, 'proj'), isNull);
    });
  });
}
