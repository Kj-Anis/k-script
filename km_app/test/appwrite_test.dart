/// Appwrite: URL building, validation and the document-to-account mapping.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/models/appwrite_config.dart';
import 'package:km_app/services/appwrite_source.dart';

void main() {
  const config = AppwriteConfig(
    endpoint: 'https://cloud.appwrite.io/v1',
    projectId: 'proj',
    apiKey: 'standard_key',
    databaseId: 'main',
    collectionId: 'tokens',
    pageSize: 50,
  );

  group('config', () {
    test('normalizes the endpoint once', () {
      expect(config.normalizedEndpoint, 'https://cloud.appwrite.io/v1');
      expect(
        config.copyWith(endpoint: 'https://my.appwrite.io/').normalizedEndpoint,
        'https://my.appwrite.io/v1',
      );
      expect(
        config.copyWith(endpoint: 'http://localhost/v1').normalizedEndpoint,
        'http://localhost/v1',
      );
    });

    test('builds a paginated documents path', () {
      final path = config.documentsPath(offset: 100);
      expect(path, contains('/databases/main/collections/tokens/documents'));
      expect(path, contains('limit(50)'));
      expect(path, contains('offset(100)'));
      expect(path, contains('orderAsc'));
    });

    test('validate names the first missing field', () {
      expect(const AppwriteConfig().validate(), isNotEmpty);
      expect(config.validate(), isEmpty);
      expect(
        config.copyWith(pageSize: 0).validate(),
        contains('the page size must be between 1 and 100'),
      );
      expect(
        config.copyWith(endpoint: 'not a url').validate(),
        contains('the Appwrite endpoint must be an absolute URL'),
      );
    });

    test('round-trips through JSON', () {
      final restored = AppwriteConfig.fromJson(config.toJson());
      expect(restored.endpoint, config.endpoint);
      expect(restored.projectId, 'proj');
      expect(restored.apiKey, 'standard_key');
      expect(restored.pageSize, 50);
      expect(restored.collectionId, 'tokens');
    });
  });

  group('documents', () {
    test('maps a document with the default fields', () {
      final account = AppwriteSource.mapDocument(config, {
        '\$id': 'doc1',
        'token': 'ghp_abc',
        'login': 'mapi299',
        'note': 'from appwrite',
      });

      expect(account, isNotNull);
      expect(account!.key, 'mapi299');
      expect(account.login, 'mapi299');
      expect(account.token, 'ghp_abc');
      expect(account.note, 'from appwrite');
    });

    test('falls back to the document id when there is no login', () {
      final account = AppwriteSource.mapDocument(config, {
        '\$id': 'doc1',
        'token': 'ghp_abc',
      });
      expect(account!.key, 'doc1');
      expect(account.login, isEmpty);
    });

    test('custom attribute names are honoured', () {
      final custom = config.copyWith(
        tokenField: 'secret',
        loginField: 'username',
        noteField: 'comment',
      );
      final account = AppwriteSource.mapDocument(custom, {
        '\$id': 'doc1',
        'secret': 'ghp_abc',
        'username': 'someone',
        'comment': 'hello',
      });

      expect(account!.token, 'ghp_abc');
      expect(account.login, 'someone');
      expect(account.note, 'hello');
    });

    test('a document without a token is skipped with a warning', () {
      final warnings = <String>[];
      final account = AppwriteSource.mapDocument(
        config,
        {'\$id': 'doc9', 'login': 'someone'},
        warnings,
      );

      expect(account, isNull);
      expect(warnings.single, contains('has no "token" value'));
    });

    test('parsePage keeps total and skips non-object documents', () {
      final page = AppwriteSource.parsePage(
        '{"total": 3, "documents": ['
        '{"\$id": "a", "token": "t1"},'
        '"junk",'
        '{"\$id": "b", "token": "t2"}]}',
      );

      expect(page.total, 3);
      expect(page.documents, hasLength(2));
      expect(page.documents[1]['\$id'], 'b');
      expect(
        () => AppwriteSource.parsePage('[]'),
        throwsFormatException,
      );
    });
  });
}
