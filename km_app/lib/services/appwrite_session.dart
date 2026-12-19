/// A user session for Appwrite Realtime.
///
/// Realtime refuses API keys ("We currently are not offering access to realtime
/// with Server SDKs and an API key"), so KM logs in as a dedicated read-only
/// fleet user and subscribes with that session cookie. The cookie is the only
/// thing this class produces; every read and write still goes through the API
/// key in [AppwriteSource].
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/errors.dart';
import '../models/appwrite_config.dart';
import 'tls_service.dart';

class AppwriteSession {
  AppwriteSession({required this.tls});

  final TlsService tls;

  /// `POST /account/sessions/email`. Returns the cookie header value
  /// (`a_session_<project>=...`) or null when Appwrite rejected the password.
  Future<String?> login(
    AppwriteConfig config, {
    required String email,
    required String password,
  }) async {
    final uri = Uri.parse(
      '${config.normalizedEndpoint}/account/sessions/email',
    );
    final payload = utf8.encode(
      jsonEncode({'email': email.trim(), 'password': password}),
    );
    while (true) {
      final client = tls.createClient(timeout: const Duration(seconds: 30));
      try {
        final request = await client
            .postUrl(uri)
            .timeout(const Duration(seconds: 30));
        request.headers.set('X-Appwrite-Project', config.projectId.trim());
        request.headers.set(
          'X-Appwrite-Response-Format',
          appwriteResponseFormat,
        );
        request.headers.contentType = ContentType.json;
        request.headers.contentLength = payload.length;
        request.add(payload);
        final response = await request.close().timeout(
          const Duration(seconds: 30),
        );
        final body = await response
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 30));
        if (response.statusCode == 401) {
          return null;
        }
        if (response.statusCode >= 400) {
          throw ApiError(
            response.statusCode,
            uri.path,
            _messageOf(body) ?? 'Appwrite returned HTTP ${response.statusCode}',
          );
        }
        return sessionCookie(
          response.headers[HttpHeaders.setCookieHeader],
          config.projectId,
        );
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
        throw ApiError(0, uri.path, 'the Appwrite login timed out');
      } finally {
        client.close(force: true);
      }
    }
  }

  /// Pick the project session cookie out of the `Set-Cookie` headers.
  ///
  /// Appwrite sends both `a_session_<project>` and a `_legacy` twin; the first
  /// is the one Realtime expects. One header line can carry several cookies, so
  /// the value is split on commas before the attributes are dropped.
  static String? sessionCookie(Iterable<String>? setCookie, String projectId) {
    final want = 'a_session_${projectId.trim().toLowerCase()}';
    String? exact;
    String? legacy;
    for (final raw in setCookie ?? const <String>[]) {
      for (final piece in raw.split(',')) {
        final pair = piece.split(';').first.trim();
        final eq = pair.indexOf('=');
        if (eq <= 0 || eq == pair.length - 1) {
          continue;
        }
        final name = pair.substring(0, eq).trim();
        if (name == want && exact == null) {
          exact = pair;
        } else if (name == '${want}_legacy' && legacy == null) {
          legacy = pair;
        }
      }
    }
    return exact ?? legacy;
  }

  static String? _messageOf(String body) {
    try {
      final data = jsonDecode(body);
      if (data is Map && data['message'] != null) {
        return data['message'].toString();
      }
    } on Object {
      return null;
    }
    return null;
  }
}
