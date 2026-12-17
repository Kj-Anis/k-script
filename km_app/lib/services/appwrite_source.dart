/// Fetch the account tokens stored in an Appwrite collection.
///
/// The app talks to the Appwrite REST API directly (no SDK, no plugin), with
/// the project id and an API key that can read the collection:
/// `GET {endpoint}/databases/{db}/collections/{collection}/documents`.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/errors.dart';
import '../models/account.dart';
import '../models/appwrite_config.dart';
import 'tls_service.dart';

class AppwriteFetch {
  const AppwriteFetch({
    required this.accounts,
    required this.total,
    this.warnings = const [],
  });

  final List<Account> accounts;

  /// `total` as reported by Appwrite (may exceed what was fetched).
  final int total;
  final List<String> warnings;
}

class AppwriteSource {
  AppwriteSource({required this.tls});

  final TlsService tls;

  /// Read every page and map the documents to accounts.
  Future<AppwriteFetch> fetch(AppwriteConfig config) async {
    final errors = config.validate();
    if (errors.isNotEmpty) {
      throw PipelineException(errors.first);
    }
    final accounts = <Account>[];
    final warnings = <String>[];
    final seenTokens = <String>{};
    var offset = 0;
    var total = 0;

    while (true) {
      final page = await _documents(config, offset);
      total = page.total;
      final documents = page.documents;
      for (final document in documents) {
        final account = mapDocument(config, document, warnings);
        if (account == null) {
          continue;
        }
        if (!seenTokens.add(account.token)) {
          continue;
        }
        accounts.add(account);
      }
      offset += documents.length.toInt();
      if (documents.isEmpty || offset >= total) {
        break;
      }
      if (documents.length < config.pageSize) {
        break;
      }
    }
    return AppwriteFetch(accounts: accounts, total: total, warnings: warnings);
  }

  Future<AppwritePage> _documents(AppwriteConfig config, int offset) async {
    final uri = Uri.parse(
      '${config.normalizedEndpoint}${config.documentsPath(offset: offset)}',
    );
    final path = uri.path;

    while (true) {
      final client = tls.createClient(timeout: const Duration(seconds: 30));
      try {
        final request =
            await client.getUrl(uri).timeout(const Duration(seconds: 30));
        request.headers.set('X-Appwrite-Project', config.projectId.trim());
        request.headers.set('X-Appwrite-Key', config.apiKey.trim());
        request.headers.set('X-Appwrite-Response-Format', '1.6.0');
        request.headers.set(HttpHeaders.acceptHeader, 'application/json');
        final response =
            await request.close().timeout(const Duration(seconds: 30));
        final body = await response
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 30));
        if (response.statusCode >= 400) {
          throw ApiError(
            response.statusCode,
            path,
            _messageOf(body) ?? 'Appwrite returned HTTP ${response.statusCode}',
          );
        }
        final data = jsonDecode(body);
        if (data is! Map) {
          throw ApiError(response.statusCode, path, 'unexpected Appwrite reply');
        }
        return AppwritePage(
          total: data['total'] is num ? (data['total'] as num).toInt() : 0,
          documents: data['documents'] is List
              ? [
                  for (final item in data['documents'] as List)
                    if (item is Map) Map<String, dynamic>.from(item),
                ]
              : const [],
        );
      } on HandshakeException {
        if (tls.nextSource()) {
          continue;
        }
        throw ApiError(0, path, 'TLS verification failed for the Appwrite endpoint');
      } on SocketException catch (error) {
        throw ApiError(0, path, error.message);
      } on TimeoutException {
        throw ApiError(0, path, 'the Appwrite request timed out');
      } finally {
        client.close(force: true);
      }
    }
  }

  static String _field(Map<String, dynamic> document, String name) {
    final value = document[name.trim()];
    return value == null ? '' : value.toString().trim();
  }

  /// Map one document to an account. Public so the mapping is testable without
  /// an Appwrite instance; returns null when the token attribute is missing.
  static Account? mapDocument(
    AppwriteConfig config,
    Map<String, dynamic> document, [
    List<String>? warnings,
  ]) {
    final token = _field(document, config.tokenField);
    if (token.isEmpty) {
      warnings?.add(
        'document ${document['\$id'] ?? '?'} has no '
        '"${config.tokenField}" value; skipped',
      );
      return null;
    }
    final login = _field(document, config.loginField);
    final note = _field(document, config.noteField);
    final id = (document['\$id'] ?? '').toString();
    return Account(
      key: (login.isNotEmpty ? login : id).trim(),
      token: token,
      login: login,
      note: note,
      source: AccountSource.appwrite,
    );
  }

  /// Parse a documents list response (`{total, documents}`).
  static AppwritePage parsePage(String body) {
    final data = jsonDecode(body);
    if (data is! Map) {
      throw const FormatException('unexpected Appwrite reply');
    }
    final documents = data['documents'];
    return AppwritePage(
      total: data['total'] is num ? (data['total'] as num).toInt() : 0,
      documents: documents is List
          ? [
              for (final item in documents)
                if (item is Map) Map<String, dynamic>.from(item),
            ]
          : const [],
    );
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

class AppwritePage {
  const AppwritePage({required this.total, required this.documents});

  final int total;
  final List<Map<String, dynamic>> documents;
}
