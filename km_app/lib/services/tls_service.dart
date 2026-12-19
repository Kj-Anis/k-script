/// TLS trust handling for the REST calls.
///
/// Dart verifies against the platform store by default (the Windows root
/// store), which is exactly what is needed on this workstation. A PEM bundle
/// can be supplied for a trimmed store, and — like the CLI — a failed
/// handshake moves to the next trust source once instead of failing the run.
library;

import 'dart:convert';
import 'dart:io';

import '../core/fleet_ca.dart';

/// One place certificates can come from. `pemPath == null` is the platform store.
class TrustSource {
  const TrustSource(this.label, [this.pemPath]);

  final String label;
  final String? pemPath;

  bool get isSystemStore => pemPath == null;
}

class TlsProbeResult {
  const TlsProbeResult({
    required this.ok,
    required this.source,
    this.error = '',
    this.attempts = const [],
  });

  final bool ok;
  final String source;
  final String error;
  final List<String> attempts;
}

class TlsService {
  TlsService({this.insecure = false, String? caBundlePath})
      : _explicitBundle = caBundlePath;

  bool insecure;
  String? _explicitBundle;

  int _index = 0;
  SecurityContext? _context;
  String _contextLabel = '';
  final List<String> _failures = [];

  set caBundlePath(String? value) {
    if (_explicitBundle == value) {
      return;
    }
    _explicitBundle = value;
    reset();
  }

  String? get caBundlePath => _explicitBundle;

  List<String> get failures => List.unmodifiable(_failures);

  /// Every trust source, best guess first; the platform store comes last.
  List<TrustSource> get sources {
    if (insecure) {
      return const [TrustSource('insecure (no verification)')];
    }
    final list = <TrustSource>[];
    final seen = <String>{};

    void add(String path, String kind) {
      if (path.isEmpty || !File(path).existsSync()) {
        return;
      }
      final key = path.toLowerCase();
      if (!seen.add(key)) {
        return;
      }
      list.add(TrustSource('$kind ($path)', path));
    }

    final env = Platform.environment['SSL_CERT_FILE'];
    if (env != null) {
      add(env, 'SSL_CERT_FILE');
    }
    final bundle = _explicitBundle;
    if (bundle != null) {
      add(bundle, 'PEM bundle');
    }
    list.add(const TrustSource('Windows certificate store'));
    return list;
  }

  String get currentSource =>
      sources.isEmpty ? 'the system store' : sources[_index.clamp(0, sources.length - 1)].label;

  SecurityContext context() {
    final cached = _context;
    if (cached != null) {
      return cached;
    }
    if (insecure) {
      _context = SecurityContext(withTrustedRoots: false);
      _contextLabel = 'insecure (no verification)';
      return _context!;
    }
    final list = sources;
    while (_index < list.length) {
      final source = list[_index];
      try {
        final context = source.isSystemStore
            ? _systemStoreContext()
            : (SecurityContext(withTrustedRoots: false)
              ..setTrustedCertificates(source.pemPath!));
        _context = context;
        _contextLabel = source.label;
        return context;
      } on Object catch (error) {
        _failures.add('${source.label}: $error');
        _index += 1;
      }
    }
    _index = (list.length - 1).clamp(0, list.length);
    _context = _systemStoreContext();
    _contextLabel = 'the system store';
    return _context!;
  }

  /// The platform store plus the public Appwrite CA chain shipped in the app.
  /// A trimmed Windows Server image can lack the Starfield root, which would
  /// otherwise fail every Appwrite request with a TLS verification error.
  SecurityContext _systemStoreContext() {
    final context = SecurityContext(withTrustedRoots: true);
    try {
      context.setTrustedCertificatesBytes(utf8.encode(fleetCaPem));
    } on Object {
      // Never let an embedded extra break the platform store.
    }
    return context;
  }

  /// Move to the next source after a verification failure.
  bool nextSource() {
    if (insecure) {
      return false;
    }
    if (_index + 1 >= sources.length) {
      return false;
    }
    _index += 1;
    _context = null;
    return true;
  }

  void reset() {
    _index = 0;
    _context = null;
    _contextLabel = '';
    _failures.clear();
  }

  /// A fresh client; callers close it. One per request keeps TLS switching
  /// simple and the connection count low.
  HttpClient createClient({Duration timeout = const Duration(seconds: 30)}) {
    final client = HttpClient(context: context())
      ..connectionTimeout = timeout
      ..idleTimeout = const Duration(seconds: 15)
      ..userAgent = 'km-app/1.0';
    if (insecure) {
      client.badCertificateCallback = (cert, host, port) => true;
    }
    return client;
  }

  /// Try one handshake per trust source until GitHub answers.
  Future<TlsProbeResult> probe({String host = 'api.github.com'}) async {
    final attempts = <String>[];
    final list = sources;
    for (var index = 0; index < list.length; index++) {
      final source = list[index];
      _index = index;
      _context = null;
      final client = createClient(timeout: const Duration(seconds: 10));
      try {
        final request = await client
            .headUrl(Uri.parse('https://$host'))
            .timeout(const Duration(seconds: 10));
        final response = await request.close().timeout(const Duration(seconds: 10));
        await response.drain<void>();
        attempts.add('${source.label}: HTTP ${response.statusCode}');
        return TlsProbeResult(
          ok: true,
          source: source.label,
          attempts: attempts,
        );
      } on Object catch (error) {
        attempts.add('${source.label}: ${_short(error)}');
      } finally {
        client.close(force: true);
      }
    }
    return TlsProbeResult(
      ok: false,
      source: list.isEmpty ? 'the system store' : list.last.label,
      error: attempts.isEmpty ? 'no trust source could be tried' : attempts.last,
      attempts: attempts,
    );
  }

  String get activeLabel => _contextLabel.isEmpty ? currentSource : _contextLabel;

  static String _short(Object error) {
    final text = error.toString();
    return text.length <= 160 ? text : '${text.substring(0, 159)}…';
  }
}
