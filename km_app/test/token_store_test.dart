/// The token file: insert, update, duplicate, remove, and the login key.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/models/token_check.dart';
import 'package:km_app/services/token_store.dart';

import 'support/fakes.dart';

void main() {
  late Directory dir;
  late TokenStore store;

  TokenCheck check(String login) => TokenCheck(
        ok: true,
        checkedAt: DateTime.utc(2026, 12, 17, 9),
        login: login,
        scopes: 'repo, codespace',
        codespaces: '2',
      );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('km-token-test');
    store = TokenStore(
      file: File('${dir.path}/codespaces-tokens.json'),
      clock: FakeClock(),
    );
  });

  tearDown(() async {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  test('adds a verified token under its login', () async {
    final result = await store.store('ghp_abc', check('mapi299'));

    expect(result.action, StoreAction.added);
    expect(result.key, 'mapi299');

    final raw = jsonDecode(await store.file.readAsString())
        as Map<String, dynamic>;
    expect(raw['mapi299']['token'], 'ghp_abc');
    expect(raw['mapi299']['login'], 'mapi299');
    expect(raw['mapi299']['state'], 'ok');
    expect(raw['mapi299']['codespaces'], '2');
    expect(raw['mapi299']['created_at'], isNotEmpty);

    final accounts = await store.loadAccounts();
    expect(accounts, hasLength(1));
    expect(accounts.first.key, 'mapi299');
    expect(accounts.first.login, 'mapi299');
    expect(accounts.first.hasToken, isTrue);
  });

  test('the same token twice is a duplicate', () async {
    await store.store('ghp_abc', check('mapi299'));
    final second = await store.store('ghp_abc', check('mapi299'));
    expect(second.action, StoreAction.duplicate);
    expect(second.key, 'mapi299');
  });

  test('a new token for the same login updates the entry', () async {
    await store.store('ghp_old', check('mapi299'));
    final second = await store.store('ghp_new', check('mapi299'));

    expect(second.action, StoreAction.updated);
    final accounts = await store.loadAccounts();
    expect(accounts, hasLength(1));
    expect(accounts.first.token, 'ghp_new');
  });

  test('two logins that differ only by case share the key', () async {
    await store.store('ghp_a', check('Mapi299'));
    final second = await store.store('ghp_b', check('mapi299'));
    expect(second.key, 'Mapi299');
    expect(second.action, StoreAction.updated);
  });

  test('a token without a login gets a unique fallback key', () async {
    final first = await store.store('ghp_a', check(''));
    final second = await store.store('ghp_b', check(''));

    expect(first.key, 'default');
    expect(second.key, 'default-2');
  });

  test('remove reports presence and rewrites the file', () async {
    await store.store('ghp_a', check('mapi299'));
    expect(await store.remove('mapi299'), isTrue);
    expect(await store.remove('mapi299'), isFalse);
    expect(await store.loadAccounts(), isEmpty);
  });

  test('an unreadable file is reported, not thrown', () async {
    await store.file.writeAsString('{broken');
    final raw = await store.readRaw();

    expect(raw, isEmpty);
    expect(store.lastError, contains('could not read'));
    expect(await store.loadAccounts(), isEmpty);
  });
}
