/// HTTP probes of the forwarded webtop URL.
library;

import 'dart:async';
import 'dart:io';

import 'tls_service.dart';

abstract class WebProbe {
  /// The HTTP status, or null when the URL did not answer at all.
  Future<int?> status(
    String url, {
    Duration timeout = const Duration(seconds: 15),
  });
}

class HttpWebProbe implements WebProbe {
  HttpWebProbe(this.tls);

  final TlsService tls;

  @override
  Future<int?> status(
    String url, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null) {
      return null;
    }
    while (true) {
      final client = tls.createClient(timeout: timeout);
      try {
        final request = await client.getUrl(uri).timeout(timeout);
        request.headers.set(HttpHeaders.userAgentHeader, 'Mozilla/5.0');
        final response = await request.close().timeout(timeout);
        await response.drain<void>().timeout(timeout);
        return response.statusCode;
      } on HandshakeException {
        if (tls.nextSource()) {
          continue;
        }
        return null;
      } on Object {
        return null;
      } finally {
        client.close(force: true);
      }
    }
  }
}
