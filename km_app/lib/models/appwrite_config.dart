/// Connection settings for the Appwrite database that stores the account
/// tokens. The app reads the documents directly over the REST API; no SDK.
library;

class AppwriteConfig {
  const AppwriteConfig({
    this.endpoint = 'https://cloud.appwrite.io/v1',
    this.projectId = '',
    this.apiKey = '',
    this.databaseId = '',
    this.collectionId = '',
    this.tokenField = 'token',
    this.loginField = 'login',
    this.noteField = 'note',
    this.pageSize = 100,
  });

  /// e.g. `https://cloud.appwrite.io/v1`
  final String endpoint;
  final String projectId;

  /// An Appwrite API key with `documents.read` on the collection.
  final String apiKey;
  final String databaseId;
  final String collectionId;

  /// Document attribute names to map.
  final String tokenField;
  final String loginField;
  final String noteField;

  /// Documents per request (Appwrite caps this at 100).
  final int pageSize;

  bool get isConfigured =>
      endpoint.trim().isNotEmpty &&
      projectId.trim().isNotEmpty &&
      apiKey.trim().isNotEmpty &&
      databaseId.trim().isNotEmpty &&
      collectionId.trim().isNotEmpty;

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

  String documentsPath({int offset = 0, int? limit}) {
    final size = limit ?? pageSize;
    return '/databases/${Uri.encodeComponent(databaseId.trim())}'
        '/collections/${Uri.encodeComponent(collectionId.trim())}/documents'
        '?queries%5B%5D=limit($size)&queries%5B%5D=offset($offset)'
        '&queries%5B%5D=orderAsc(%22%24createdAt%22)';
  }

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
      errors.add('the database id and collection id are both required');
    }
    if (tokenField.trim().isEmpty) {
      errors.add('the token attribute name is required');
    }
    if (pageSize < 1 || pageSize > 100) {
      errors.add('the page size must be between 1 and 100');
    }
    return errors;
  }

  AppwriteConfig copyWith({
    String? endpoint,
    String? projectId,
    String? apiKey,
    String? databaseId,
    String? collectionId,
    String? tokenField,
    String? loginField,
    String? noteField,
    int? pageSize,
  }) {
    return AppwriteConfig(
      endpoint: endpoint ?? this.endpoint,
      projectId: projectId ?? this.projectId,
      apiKey: apiKey ?? this.apiKey,
      databaseId: databaseId ?? this.databaseId,
      collectionId: collectionId ?? this.collectionId,
      tokenField: tokenField ?? this.tokenField,
      loginField: loginField ?? this.loginField,
      noteField: noteField ?? this.noteField,
      pageSize: pageSize ?? this.pageSize,
    );
  }

  Map<String, dynamic> toJson() => {
        'endpoint': endpoint,
        'projectId': projectId,
        'apiKey': apiKey,
        'databaseId': databaseId,
        'collectionId': collectionId,
        'tokenField': tokenField,
        'loginField': loginField,
        'noteField': noteField,
        'pageSize': pageSize,
      };

  factory AppwriteConfig.fromJson(Map<String, dynamic> json) {
    const fallback = AppwriteConfig();
    return AppwriteConfig(
      endpoint: (json['endpoint'] ?? fallback.endpoint).toString(),
      projectId: (json['projectId'] ?? '').toString(),
      apiKey: (json['apiKey'] ?? '').toString(),
      databaseId: (json['databaseId'] ?? '').toString(),
      collectionId: (json['collectionId'] ?? '').toString(),
      tokenField: (json['tokenField'] ?? fallback.tokenField).toString(),
      loginField: (json['loginField'] ?? fallback.loginField).toString(),
      noteField: (json['noteField'] ?? fallback.noteField).toString(),
      pageSize: json['pageSize'] is num
          ? (json['pageSize'] as num).toInt().clamp(1, 100)
          : fallback.pageSize,
    );
  }
}
