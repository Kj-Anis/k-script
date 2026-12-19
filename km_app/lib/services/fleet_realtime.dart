/// Live row updates for the fleet table.
///
/// Appwrite Realtime is a WebSocket that speaks a small JSON protocol:
///
/// ```
/// <- {"type":"connected","data":{"user":{...}}}
/// -> {"type":"subscribe","data":[{"subscriptionId":"fleet-rows",
///      "channels":["tablesdb.git_token.tables.github_accounts.rows"],
///      "queries":[]}]}
/// <- {"type":"event","data":{"events":[...],"payload":{...}}}
/// ```
///
/// The connection needs a user session (the API key cannot subscribe), so it is
/// opened with the cookie [AppwriteSession] returns. When the socket drops the
/// loop reconnects with a doubling delay; [start] and [stop] are the whole
/// lifecycle.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/runtime.dart';
import '../models/appwrite_config.dart';
import '../models/fleet_event.dart';
import 'appwrite_session.dart';
import 'tls_service.dart';

/// One WebSocket, as far as this file cares: frames in, frames out.
abstract class RealtimeSocket {
  Stream<String> get messages;
  void send(String frame);
  Future<void> close();
}

typedef RealtimeConnector = Future<RealtimeSocket> Function(
  Uri uri,
  Map<String, String> headers,
);

/// The real thing, over `dart:io`.
class WebSocketRealtimeSocket implements RealtimeSocket {
  WebSocketRealtimeSocket(this._socket, [this._client]);

  final WebSocket _socket;
  final HttpClient? _client;

  @override
  late final Stream<String> messages = _socket
      .map((frame) => frame is String ? frame : utf8.decode(frame as List<int>))
      .where((frame) => frame.trim().isNotEmpty);

  @override
  void send(String frame) => _socket.add(frame);

  @override
  Future<void> close() async {
    try {
      await _socket.close();
    } finally {
      _client?.close(force: true);
    }
  }
}

class FleetRealtime {
  FleetRealtime({
    required this.config,
    required this.session,
    required this.email,
    required this.password,
    required this.log,
    RealtimeConnector? connector,
    this.onState,
    this.retryDelay = const Duration(seconds: 5),
    this.maxRetryDelay = const Duration(seconds: 60),
  }) : _connector =
           connector ??
           ((uri, headers) => _connect(uri, headers, session.tls));

  final AppwriteConfig config;
  final AppwriteSession session;
  final String email;
  final String password;
  final LogSink log;

  /// Told when the socket comes up and when it drops, so the UI can show it.
  final void Function(bool connected)? onState;

  /// First reconnect delay; doubles up to [maxRetryDelay].
  final Duration retryDelay;
  final Duration maxRetryDelay;

  final RealtimeConnector _connector;
  final StreamController<FleetEvent> _events =
      StreamController<FleetEvent>.broadcast();
  final Completer<void> _stopped = Completer<void>();

  RealtimeSocket? _socket;
  Future<void>? _loop;
  bool _closed = false;
  bool _connected = false;

  /// Row changes, one event per write Appwrite accepts.
  Stream<FleetEvent> get events => _events.stream;

  /// True between the `connected` frame and the socket closing.
  bool get connected => _connected;

  /// Open the connection and keep it open until [stop].
  void start() {
    if (_loop != null) {
      return;
    }
    _loop = _run().whenComplete(() {
      _loop = null;
    });
  }

  Future<void> stop() async {
    if (_closed) {
      return;
    }
    _closed = true;
    if (!_stopped.isCompleted) {
      _stopped.complete();
    }
    final socket = _socket;
    _socket = null;
    await socket?.close();
    await _events.close();
  }

  /// Wait for [stop] to finish the loop, so a test can assert the teardown.
  Future<void> get done => _loop ?? Future<void>.value();

  Future<void> _run() async {
    var delay = retryDelay;
    while (!_closed) {
      RealtimeSocket? socket;
      var subscribed = false;
      try {
        final cookie = await session.login(
          config,
          email: email,
          password: password,
        );
        if (cookie == null) {
          log('live: Appwrite rejected the fleet login for $email');
        } else {
          socket = await _connector(config.realtimeUri, {
            HttpHeaders.cookieHeader: cookie,
          });
          _socket = socket;
          await for (final frame in socket.messages) {
            if (_closed) {
              break;
            }
            final handled = _handle(frame);
            if (handled == _FrameKind.connected && !subscribed) {
              subscribed = true;
              delay = retryDelay;
              _setConnected(true);
              _subscribe(socket);
              log('live: subscribed to ${config.realtimeChannel}');
            }
            if (handled == _FrameKind.error) {
              log('live: Appwrite said ${_short(frame)}');
            }
          }
          if (!_closed) {
            log('live: the connection closed; reconnecting');
          }
        }
      } on Object catch (error) {
        if (!_closed) {
          log('live: ${_short(error)}');
        }
      } finally {
        _setConnected(false);
        _socket = null;
        await socket?.close();
      }
      if (_closed) {
        break;
      }
      log('live: retrying in ${delay.inSeconds}s');
      await _pause(delay);
      final doubled = delay * 2;
      delay = doubled > maxRetryDelay ? maxRetryDelay : doubled;
    }
  }

  /// Classify one frame and forward a row event. Returns what the frame was so
  /// the loop knows when to subscribe.
  _FrameKind _handle(String frame) {
    final data = _decode(frame);
    if (data == null) {
      return _FrameKind.other;
    }
    switch ((data['type'] ?? '').toString()) {
      case 'connected':
        return _FrameKind.connected;
      case 'error':
        return _FrameKind.error;
      case 'event':
        final event = FleetEvent.fromFrame(frame);
        if (event != null && !_events.isClosed) {
          _events.add(event);
        }
        return _FrameKind.event;
      default:
        return _FrameKind.other;
    }
  }

  /// Set the flag and tell the listener, once per change.
  void _setConnected(bool connected) {
    if (_connected == connected) {
      return;
    }
    _connected = connected;
    onState?.call(connected);
  }

  void _subscribe(RealtimeSocket socket) {
    socket.send(
      jsonEncode({
        'type': 'subscribe',
        'data': [
          {
            'subscriptionId': 'fleet-rows',
            'channels': [config.realtimeChannel],
            'queries': <String>[],
          },
        ],
      }),
    );
  }

  Future<void> _pause(Duration delay) {
    if (_closed) {
      return Future<void>.value();
    }
    return Future.any([Future<void>.delayed(delay), _stopped.future]);
  }

  static Future<RealtimeSocket> _connect(
    Uri uri,
    Map<String, String> headers,
    TlsService tls,
  ) async {
    // Use the same trust context as the REST calls (platform store + bundled
    // Appwrite CA chain) instead of WebSocket.connect's default client.
    final client = tls.createClient(timeout: const Duration(seconds: 30));
    try {
      final socket = await WebSocket.connect(
        uri.toString(),
        headers: headers,
        customClient: client,
      );
      return WebSocketRealtimeSocket(socket, client);
    } on Object {
      client.close(force: true);
      rethrow;
    }
  }

  static Map<String, dynamic>? _decode(String frame) {
    try {
      final data = jsonDecode(frame);
      return data is Map ? Map<String, dynamic>.from(data) : null;
    } on FormatException {
      return null;
    }
  }

  static String _short(Object error) {
    final text = error.toString().replaceAll('\n', ' ');
    return text.length <= 160 ? text : '${text.substring(0, 159)}…';
  }
}

enum _FrameKind { connected, event, error, other }
