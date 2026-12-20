/// Connection settings for the Appwrite database that stores the fleet table.
///
/// KM talks to the Appwrite TablesDB REST API directly (no SDK, no plugin):
/// `GET|POST|PATCH {endpoint}/tablesdb/{db}/tables/{table}/rows`.
///
/// The column names are fixed by the shared table and live in `FleetColumns`;
/// this class only carries the connection details.
library;

import 'dart:convert';

/// Sent on every request. The rows API is routed by this header on Appwrite 2.x.
const String appwriteResponseFormat = '1.8.0';

class AppwriteConfig {
  const AppwriteConfig({
    this.endpoint = 'https://cloud.appwrite.io/v1',
    this.projectId = '',
    this.apiKey = '',
    this.databaseId = '',
    this.collectionId = '',
    this.pageSize = 100,
    this.fallback,
  });

  /// e.g. `https://sgp.cloud.appwrite.io/v1`
  final String endpoint;
  final String projectId;

  /// An Appwrite API key with `rows.read` and `rows.write` on the table.
  final String apiKey;
  final String databaseId;

  /// The table id — `github_accounts` in the Git Token database. The name is
  /// kept from the first version so existing `settings.json` files still load.
  final String collectionId;

  /// Rows per request (Appwrite caps this at 100).
  final int pageSize;

  /// Optional second project/table used when the primary project answers with
  /// an Appwrite plan/quota/rate limit. Expected to hold the same fleet table
  /// (a clone), so the app can keep reading and claiming without waiting for
  /// the limit to reset.
  final AppwriteConfig? fallback;

  bool get isConfigured =>
      endpoint.trim().isNotEmpty &&
      projectId.trim().isNotEmpty &&
      apiKey.trim().isNotEmpty &&
      databaseId.trim().isNotEmpty &&
      collectionId.trim().isNotEmpty;

  /// A fallback object with only the default endpoint set is treated as blank.
  bool get isBlank =>
      projectId.trim().isEmpty &&
      apiKey.trim().isEmpty &&
      databaseId.trim().isEmpty &&
      collectionId.trim().isEmpty;

  /// Fallback connections in try order, walked through the nested chain so a
  /// primary can have more than one fallback project. Blank entries are skipped.
  List<AppwriteConfig> get fallbackChain {
    final chain = <AppwriteConfig>[];
    var current = fallback;
    var guard = 0;
    while (current != null && guard < 16) {
      if (!current.isBlank) {
        chain.add(current);
      }
      current = current.fallback;
      guard += 1;
    }
    return chain;
  }

  /// Configured fallback connections ready to use, without nested chains.
  List<AppwriteConfig> get usableFallbacks => [
    for (final item in fallbackChain)
      if (item.isConfigured) item.detached(),
  ];

  bool get hasUsableFallback => usableFallbacks.isNotEmpty;

  /// ` → projB → projC` for UI subtitles; empty when no fallback is set.
  String get fallbackProjectLabel {
    final ids = [
      for (final item in usableFallbacks)
        if (item.projectId.trim().isNotEmpty) item.projectId.trim(),
    ];
    return ids.isEmpty ? '' : ' → ${ids.join(' → ')}';
  }

  /// This connection without its fallback chain, suitable for a single claim's
  /// write-back target.
  AppwriteConfig detached() => copyWith(fallback: null);

  String get normalizedEndpoint {
    var value = endpoint.trim();
    if (value.endsWith('/')) {
      value = value.substring(0, value.length - 1);
    }
    if (!value.endsWith('/v1')) {
      value = '$value/v1';
    }
    return value;
  }

  /// `POST .../rows` — no query string; the create endpoint ignores queries and
  /// a stray one only risks a validation error.
  String get rowsBasePath =>
      '/tablesdb/${Uri.encodeComponent(databaseId.trim())}'
      '/tables/${Uri.encodeComponent(collectionId.trim())}/rows';

  /// `POST /tablesdb/transactions` starts a transaction; PATCH with
  /// `{"commit": true}` applies it and answers 409 when another transaction
  /// touched the same row first.
  String get transactionsPath => '/tablesdb/transactions';

  String transactionPath(String id) =>
      '$transactionsPath/${Uri.encodeComponent(id)}';

  /// `GET .../rows` with the JSON-object queries this Appwrite build accepts
  /// (`limit(5)` in the old string form is rejected with a syntax error).
  String rowsPath({int offset = 0, int? limit, String? status}) {
    final size = (limit ?? pageSize).clamp(1, 100);
    final queries = <String>[
      jsonEncode({
        'method': 'limit',
        'values': [size],
      }),
      jsonEncode({
        'method': 'offset',
        'values': [offset],
      }),
      if (status != null && status.trim().isNotEmpty)
        jsonEncode({
          'method': 'equal',
          'attribute': 'status',
          'values': [status.trim()],
        }),
    ];
    final query = queries
        .map((item) => 'queries%5B%5D=${Uri.encodeComponent(item)}')
        .join('&');
    return '$rowsBasePath?$query';
  }

  /// `PATCH .../rows/{id}`
  String rowPath(String id) =>
      '/tablesdb/${Uri.encodeComponent(databaseId.trim())}'
      '/tables/${Uri.encodeComponent(collectionId.trim())}'
      '/rows/${Uri.encodeComponent(id)}';

  /// `wss://host/v1/realtime?project=<id>` — the endpoint every Appwrite SDK
  /// builds, with the HTTP scheme turned into the WebSocket one.
  Uri get realtimeUri {
    final base = Uri.parse(normalizedEndpoint);
    return base.replace(
      scheme: base.scheme == 'https' ? 'wss' : 'ws',
      path: '${base.path}/realtime',
      queryParameters: {'project': projectId.trim()},
    );
  }

  /// The Realtime channel for the whole table: `tablesdb.<db>.tables.<t>.rows`.
  String get realtimeChannel =>
      'tablesdb.${databaseId.trim()}.tables.${collectionId.trim()}.rows';

  List<String> validate() {
    final errors = <String>[];
    final uri = Uri.tryParse(endpoint.trim());
    if (uri == null || !uri.hasScheme || !uri.hasAuthority) {
      errors.add('the Appwrite endpoint must be an absolute URL');
    }
    if (projectId.trim().isEmpty) {
      errors.add('the Appwrite project id is missing');
    }
    if (apiKey.trim().isEmpty) {
      errors.add('the Appwrite API key is missing');
    }
    if (databaseId.trim().isEmpty || collectionId.trim().isEmpty) {
      errors.add('the database id and table id are both required');
    }
    if (pageSize < 1 || pageSize > 100) {
      errors.add('the page size must be between 1 and 100');
    }
    final backup = fallback;
    if (backup != null && !backup.isBlank) {
      for (final error in backup.validate()) {
        errors.add('fallback: $error');
      }
    }
    return errors;
  }

  /// Field-by-field comparison including the optional fallback chain.
  bool sameAs(AppwriteConfig other) {
    bool sameSingle(AppwriteConfig left, AppwriteConfig right) =>
        left.endpoint == right.endpoint &&
        left.projectId == right.projectId &&
        left.apiKey == right.apiKey &&
        left.databaseId == right.databaseId &&
        left.collectionId == right.collectionId &&
        left.pageSize == right.pageSize;
    if (!sameSingle(this, other)) {
      return false;
    }
    if (fallback == null || other.fallback == null) {
      return fallback == null && other.fallback == null;
    }
    return fallback!.sameAs(other.fallback!);
  }

  AppwriteConfig copyWith({
    String? endpoint,
    String? projectId,
    String? apiKey,
    String? databaseId,
    String? collectionId,
    int? pageSize,
    Object? fallback = _unset,
  }) {
    return AppwriteConfig(
      endpoint: endpoint ?? this.endpoint,
      projectId: projectId ?? this.projectId,
      apiKey: apiKey ?? this.apiKey,
      databaseId: databaseId ?? this.databaseId,
      collectionId: collectionId ?? this.collectionId,
      pageSize: pageSize ?? this.pageSize,
      fallback: identical(fallback, _unset)
          ? this.fallback
          : fallback as AppwriteConfig?,
    );
  }

  Map<String, dynamic> toJson() => {
    'endpoint': endpoint,
    'projectId': projectId,
    'apiKey': apiKey,
    'databaseId': databaseId,
    'collectionId': collectionId,
    'pageSize': pageSize,
    if (fallback != null) 'fallback': fallback!.toJson(),
  };

  factory AppwriteConfig.fromJson(Map<String, dynamic> json) {
    const fallback = AppwriteConfig();
    return AppwriteConfig(
      endpoint: (json['endpoint'] ?? fallback.endpoint).toString(),
      projectId: (json['projectId'] ?? '').toString(),
      apiKey: (json['apiKey'] ?? '').toString(),
      databaseId: (json['databaseId'] ?? '').toString(),
      collectionId: (json['collectionId'] ?? '').toString(),
      pageSize: json['pageSize'] is num
          ? (json['pageSize'] as num).toInt().clamp(1, 100)
          : fallback.pageSize,
      fallback: json['fallback'] is Map
          ? AppwriteConfig.fromJson(
              Map<String, dynamic>.from(json['fallback'] as Map),
            )
          : null,
    );
  }
}

const Object _unset = Object();
