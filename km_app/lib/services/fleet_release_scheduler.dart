/// Queues the server-side auto-release of KM fleet claims.
///
/// The KM API key has no `functions.*` scope, but the existing `wallet-actions`
/// function is executable by signed-in users. This logs in as the read-only
/// fleet user (the same one Realtime uses) and calls its
/// `schedule-fleet-release` action; that function schedules one execution of
/// `verify-tokens` 70 minutes later with the function's own key, so the shared
/// row goes back to inactive even when the KM app is closed or crashed.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/errors.dart';
import '../models/appwrite_config.dart';
import '../models/fleet_claim.dart';
import '../models/fleet_row.dart';
import 'appwrite_session.dart';
import 'tls_service.dart';

class FleetReleaseScheduler {
  FleetReleaseScheduler({required this.tls});

  final TlsService tls;
  String? _cookie;
  String? _sessionKey;

  /// Calls `wallet-actions` (`schedule-fleet-release`) for [claims]; returns
  /// the function response (`executionId`, `scheduledAt`, `rows`).
  ///
  /// [startedAt] maps a claim id to the moment its codespace was entered; that
  /// is what the per-account 70-minute timer counts from. When omitted the
  /// claim stamp is used (the batch behaviour).
  Future<Map<String, dynamic>> scheduleRelease(
    AppwriteConfig config, {
    required String email,
    required String password,
    required String machine,
    required List<FleetClaim> claims,
    Map<String, DateTime> startedAt = const {},
    int delayMinutes = 70,
  }) async {
    if (claims.isEmpty) {
      return const {'ok': true, 'rows': 0};
    }
    final rows = <Map<String, String>>[];
    for (final claim in claims) {
      final stamp = claim.row.lastRunAt ?? claim.row.claimedAt;
      final started = startedAt[claim.id] ?? stamp;
      rows.add({
        'id': claim.id,
        'claimStamp': stamp == null ? '' : isoStamp(stamp),
        'startedAt': started == null ? '' : isoStamp(started),
      });
    }
    final payload = <String, dynamic>{
      'action': 'schedule-fleet-release',
      'machine': machine,
      'rows': rows,
      'delayMinutes': delayMinutes,
    };
    final uri = Uri.parse(
      '${config.normalizedEndpoint}/functions/wallet-actions/executions',
    );
    final outerBody = jsonEncode({
      'body': jsonEncode(payload),
      'async': false,
      'path': '/',
      'method': 'POST',
      'headers': <String, String>{},
    });

    var cookie = await _session(
      config,
      email: email,
      password: password,
      force: false,
    );
    var reply = await _post(uri, config, cookie, outerBody);
    if (reply.status == 401) {
      _cookie = null;
      _sessionKey = null;
      cookie = await _session(
        config,
        email: email,
        password: password,
        force: true,
      );
      reply = await _post(uri, config, cookie, outerBody);
    }
    if (reply.status >= 400) {
      throw ApiError(reply.status, uri.path, _messageOf(reply.body));
    }
    final outer = _decode(reply.body);
    if (outer == null) {
      throw ApiError(reply.status, uri.path, 'unexpected Appwrite reply');
    }
    final rawInner = outer['responseBody'];
    final inner = rawInner is String
        ? _decode(rawInner)
        : (rawInner is Map
              ? Map<String, dynamic>.from(rawInner)
              : null);
    final innerStatus = outer['responseStatusCode'] is num
        ? (outer['responseStatusCode'] as num).toInt()
        : 0;
    if (inner == null ||
        innerStatus < 200 ||
        innerStatus >= 300 ||
        inner['ok'] != true) {
      final message = inner != null && inner['error'] != null
          ? inner['error'].toString()
          : 'the function did not schedule the release (HTTP $innerStatus)';
      throw ApiError(
        innerStatus > 0 ? innerStatus : reply.status,
        uri.path,
        message,
      );
    }
    return inner;
  }

  Future<String> _session(
    AppwriteConfig config, {
    required String email,
    required String password,
    required bool force,
  }) async {
    final trimmed = email.trim();
    final key =
        '${config.normalizedEndpoint}|${config.projectId}|$trimmed|${password.length}|${password.hashCode}';
    final cached = _cookie;
    if (!force && cached != null && _sessionKey == key) {
      return cached;
    }
    final cookie = await AppwriteSession(tls: tls).login(
      config,
      email: trimmed,
      password: password,
    );
    if (cookie == null || cookie.isEmpty) {
      throw const ApiError(
        401,
        '/account/sessions/email',
        'the fleet login was rejected',
      );
    }
    _cookie = cookie;
    _sessionKey = key;
    return cookie;
  }

  Future<({int status, String body})> _post(
    Uri uri,
    AppwriteConfig config,
    String cookie,
    String body,
  ) async {
    final payload = utf8.encode(body);
    while (true) {
      final client = tls.createClient(timeout: const Duration(seconds: 30));
      try {
        final request = await client
            .postUrl(uri)
            .timeout(const Duration(seconds: 30));
        request.headers.set('X-Appwrite-Project', config.projectId.trim());
        request.headers.set('X-Appwrite-Response-Format', appwriteResponseFormat);
        request.headers.set('Cookie', cookie);
        request.headers.contentType = ContentType.json;
        request.headers.contentLength = payload.length;
        request.add(payload);
        final response = await request.close().timeout(
          const Duration(seconds: 30),
        );
        final text = await response
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 30));
        return (status: response.statusCode, body: text);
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
        throw ApiError(0, uri.path, 'the Appwrite function call timed out');
      } finally {
        client.close(force: true);
      }
    }
  }

  static Map<String, dynamic>? _decode(String body) {
    try {
      final data = jsonDecode(body);
      if (data is Map) {
        return Map<String, dynamic>.from(data);
      }
    } on Object {
      // fall through
    }
    return null;
  }

  static String _messageOf(String body) {
    final data = _decode(body);
    final message = data?['message'];
    if (message != null && message.toString().trim().isNotEmpty) {
      return message.toString();
    }
    return 'Appwrite returned HTTP ${data?['code'] ?? ''}'.trim();
  }
}
