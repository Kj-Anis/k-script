/// The REST surface the pipeline needs, behind an interface so the pipeline
/// tests can run against a scripted fake instead of GitHub.
library;

import 'dart:convert';

import '../models/codespace.dart';
import '../models/token_check.dart';

class ApiResponse {
  const ApiResponse(this.status, this.headers, this.body);

  final int status;
  final Map<String, String> headers;
  final String body;

  Map<String, dynamic>? get json {
    if (body.trim().isEmpty) {
      return null;
    }
    try {
      final value = jsonDecode(body);
      return value is Map<String, dynamic> ? value : null;
    } on FormatException {
      return null;
    }
  }

  /// GitHub's `message` field, or the raw body when it is not JSON.
  String get message {
    final data = json;
    final value = data?['message'];
    if (value != null && value.toString().trim().isNotEmpty) {
      return value.toString();
    }
    return body.trim();
  }
}

abstract class CodespaceApi {
  Future<TokenCheck> verify(String token);

  Future<String> login(String token);

  Future<List<Codespace>> listCodespaces(String token);

  Future<Codespace> getCodespace(String token, String name);

  Future<Codespace?> findCodespace(
    String token, {
    String? name,
    String repo = '',
  });

  Future<Codespace> createCodespace(
    String token, {
    required String repo,
    String? machine,
    int? idleTimeout,
    String? displayName,
  });

  Future<void> startCodespace(String token, String name);

  Future<void> stopCodespace(String token, String name);

  Future<void> setIdleTimeout(String token, String name, int minutes);

  /// The `Date` header of a HEAD request, or null when it is unavailable.
  Future<DateTime?> serverTime();
}
