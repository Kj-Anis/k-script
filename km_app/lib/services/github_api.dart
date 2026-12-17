/// The GitHub REST client: the Dart port of `api()`, `api_json()` and the
/// codespace helpers in `cli/codespaces_cli.py`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/clock.dart';
import '../core/constants.dart';
import '../core/errors.dart';
import '../models/codespace.dart';
import '../models/codespace_state.dart';
import '../models/token_check.dart';
import 'codespace_api.dart';
import 'tls_service.dart';

class GitHubApi implements CodespaceApi {
  GitHubApi({
    required this.tls,
    this.baseUrl = apiBase,
    this.timeout = const Duration(seconds: 30),
    String? userAgent,
    Clock? clock,
  })  : userAgent = userAgent ?? defaultUserAgent,
        _clock = clock ?? const SystemClock();

  final TlsService tls;
  final String baseUrl;
  final Duration timeout;
  final String userAgent;
  final Clock _clock;

  Future<ApiResponse> send(
    String method,
    String path, {
    String? token,
    Map<String, dynamic>? payload,
    Duration? requestTimeout,
    bool authenticated = true,
  }) async {
    final limit = requestTimeout ?? timeout;
    final uri = Uri.parse('$baseUrl$path');

    while (true) {
      final client = tls.createClient(timeout: limit);
      try {
        final request = await client.openUrl(method, uri).timeout(limit);
        request.headers.set(HttpHeaders.userAgentHeader, userAgent);
        request.headers.set('Accept', 'application/vnd.github+json');
        request.headers.set('X-GitHub-Api-Version', '2022-11-28');
        if (authenticated && token != null && token.isNotEmpty) {
          request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
        }
        if (payload != null) {
          final body = utf8.encode(jsonEncode(payload));
          request.headers.contentType = ContentType.json;
          request.headers.contentLength = body.length;
          request.add(body);
        }
        final response = await request.close().timeout(limit);
        final body = await response
            .transform(utf8.decoder)
            .join()
            .timeout(limit);
        final headers = <String, String>{};
        response.headers.forEach((name, values) {
          headers[name.toLowerCase()] = values.join(', ');
        });
        return ApiResponse(response.statusCode, headers, body);
      } on HandshakeException catch (error) {
        if (tls.nextSource()) {
          continue;
        }
        throw ApiError(0, path, tlsHelp(error.message));
      } on SocketException catch (error) {
        throw ApiError(0, path, tlsHelp(error.message));
      } on TimeoutException {
        throw ApiError(0, path, 'timed out after ${limit.inSeconds}s');
      } on HttpException catch (error) {
        throw ApiError(0, path, tlsHelp(error.message));
      } finally {
        client.close(force: true);
      }
    }
  }

  /// JSON request; a non-2xx status becomes an [ApiError] with GitHub's message.
  Future<Map<String, dynamic>> requestJson(
    String token,
    String method,
    String path, {
    Map<String, dynamic>? payload,
    Duration? requestTimeout,
  }) async {
    final response = await send(
      method,
      path,
      token: token,
      payload: payload,
      requestTimeout: requestTimeout,
    );
    if (response.status >= 400) {
      throw ApiError(response.status, path, response.message);
    }
    if (response.body.trim().isEmpty) {
      return {'status': response.status};
    }
    final data = response.json;
    if (data == null) {
      return {'status': response.status, 'body': response.body};
    }
    return data;
  }

  @override
  Future<TokenCheck> verify(String token) async {
    final checkedAt = _clock.nowUtc();
    TokenCheck failure(String error, {bool network = false}) => TokenCheck(
          ok: false,
          checkedAt: checkedAt,
          error: error,
          network: network,
        );

    final user = await send('GET', '/user', token: token);
    if (user.status == 0) {
      return failure('could not reach api.github.com', network: true);
    }
    if (user.status != 200) {
      return failure('GET /user -> HTTP ${user.status}: '
          '${user.message.isEmpty ? 'no message' : user.message}');
    }
    final login = (user.json?['login'] ?? '').toString();
    final scopes = user.headers['x-oauth-scopes'] ?? '';

    final codespaces = await send('GET', '/user/codespaces?per_page=100', token: token);
    if (codespaces.status == 0) {
      return failure('could not reach api.github.com', network: true);
    }
    if (codespaces.status == 403) {
      return failure('GET /user/codespaces -> HTTP 403: the token lacks the '
          '`codespace` scope');
    }
    if (codespaces.status != 200) {
      return failure('GET /user/codespaces -> HTTP ${codespaces.status}: '
          '${codespaces.message.isEmpty ? 'no message' : codespaces.message}');
    }

    var summary = '';
    try {
      final data = codespaces.json ?? const {};
      final chunk = data['codespaces'];
      final items = chunk is List ? chunk : const [];
      final states = <String, int>{};
      for (final item in items) {
        final state = (item is Map ? item['state'] : null) ?? '?';
        final key = state.toString();
        states[key] = (states[key] ?? 0) + 1;
      }
      final total = data['total_count'] ?? items.length;
      summary = '$total';
      if (states.isNotEmpty) {
        final keys = states.keys.toList()..sort();
        summary += ' (${keys.map((k) => '$k=${states[k]}').join(', ')})';
      }
    } on Object {
      summary = '';
    }

    return TokenCheck(
      ok: login.isNotEmpty,
      checkedAt: checkedAt,
      login: login,
      scopes: scopes,
      codespaces: summary,
      error: login.isEmpty ? 'GET /user returned no login' : '',
    );
  }

  @override
  Future<String> login(String token) async {
    final data = await requestJson(token, 'GET', '/user');
    return (data['login'] ?? '').toString();
  }

  @override
  Future<List<Codespace>> listCodespaces(String token) async {
    final result = <Codespace>[];
    var page = 1;
    while (true) {
      final data = await requestJson(
        token,
        'GET',
        '/user/codespaces?per_page=100&page=$page',
      );
      final chunk = data['codespaces'];
      if (chunk is! List || chunk.isEmpty) {
        break;
      }
      for (final item in chunk) {
        if (item is Map) {
          result.add(Codespace.fromJson(Map<String, dynamic>.from(item)));
        }
      }
      if (chunk.length < 100) {
        break;
      }
      page += 1;
    }
    return result;
  }

  @override
  Future<Codespace> getCodespace(String token, String name) async {
    final data = await requestJson(
      token,
      'GET',
      '/user/codespaces/${Uri.encodeComponent(name)}',
    );
    return Codespace(data);
  }

  @override
  Future<Codespace?> findCodespace(
    String token, {
    String? name,
    String repo = '',
  }) async {
    final explicit = name?.trim() ?? '';
    if (explicit.isNotEmpty) {
      return getCodespace(token, explicit);
    }
    final all = await listCodespaces(token);
    final candidates = all
        .where((item) =>
            repo.isEmpty ||
            item.repo == repo ||
            item.repo.endsWith('/$repo'))
        .toList();
    if (candidates.isEmpty) {
      return null;
    }

    int order(Codespace item) {
      if (item.state.isRunning) {
        return 0;
      }
      if (item.state.isPending) {
        return 1;
      }
      if (item.state.isStopped) {
        return 2;
      }
      return 3;
    }

    // Newest first, then running before pending before stopped; the index
    // keeps the sort stable like the CLI's two sorted() calls.
    final indexed = [
      for (var i = 0; i < candidates.length; i++) (i, candidates[i]),
    ];
    indexed.sort((a, b) {
      final byState = order(a.$2).compareTo(order(b.$2));
      if (byState != 0) {
        return byState;
      }
      final left = a.$2.lastUsedAt ?? '';
      final right = b.$2.lastUsedAt ?? '';
      final byDate = right.compareTo(left);
      if (byDate != 0) {
        return byDate;
      }
      return a.$1.compareTo(b.$1);
    });
    return indexed.first.$2;
  }

  @override
  Future<Codespace> createCodespace(
    String token, {
    required String repo,
    String? machine,
    int? idleTimeout,
    String? displayName,
  }) async {
    final slash = repo.indexOf('/');
    final owner = slash >= 0 ? repo.substring(0, slash) : '';
    final name = slash >= 0 ? repo.substring(slash + 1) : repo;

    Map<String, dynamic> repository;
    try {
      repository = await requestJson(
        token,
        'GET',
        '/repos/${Uri.encodeComponent(owner)}/${Uri.encodeComponent(name)}',
      );
    } on ApiError catch (error) {
      throw PipelineException(
        'repository "$repo" is not visible with this token: ${error.message}',
      );
    }

    final payload = <String, dynamic>{'repository_id': repository['id']};
    if (machine != null && machine.isNotEmpty) {
      payload['machine'] = machine;
    }
    if (idleTimeout != null && idleTimeout > 0) {
      payload['idle_timeout_minutes'] = idleTimeout;
    }
    if (displayName != null && displayName.isNotEmpty) {
      payload['display_name'] = displayName;
    }

    final Map<String, dynamic> created;
    try {
      created = await requestJson(
        token,
        'POST',
        '/user/codespaces',
        payload: payload,
        requestTimeout: const Duration(seconds: 60),
      );
    } on ApiError catch (error) {
      if (error.status == 422 &&
          error.message.toLowerCase().contains('already exists')) {
        final existing = await findCodespace(token, repo: repo);
        if (existing != null) {
          return existing;
        }
      }
      rethrow;
    }

    final codespaceName = (created['name'] ?? '').toString();
    if (codespaceName.isEmpty) {
      throw PipelineException(
        'GitHub did not return a codespace name: $created',
      );
    }
    return Codespace(created);
  }

  @override
  Future<void> startCodespace(String token, String name) async {
    await requestJson(
      token,
      'POST',
      '/user/codespaces/${Uri.encodeComponent(name)}/start',
      payload: const {},
    );
  }

  @override
  Future<void> stopCodespace(String token, String name) async {
    try {
      await requestJson(
        token,
        'POST',
        '/user/codespaces/${Uri.encodeComponent(name)}/stop',
        payload: const {},
      );
    } on ApiError catch (error) {
      final text = error.message.toLowerCase();
      if (error.status == 404 ||
          error.status == 409 ||
          text.contains('already') ||
          text.contains('stopped')) {
        return;
      }
      rethrow;
    }
  }

  @override
  Future<void> setIdleTimeout(String token, String name, int minutes) async {
    await requestJson(
      token,
      'PATCH',
      '/user/codespaces/${Uri.encodeComponent(name)}',
      payload: {'idle_timeout_minutes': minutes},
    );
  }

  @override
  Future<DateTime?> serverTime() async {
    try {
      final response = await send('HEAD', '/', authenticated: false);
      return parseHttpDate(response.headers['date']);
    } on Object {
      return null;
    }
  }
}

/// Exposed for tests and for the round's state classification.
bool isRunning(Codespace codespace) => codespace.state == CodespaceState.available;
