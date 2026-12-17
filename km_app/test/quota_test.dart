/// The quota journal must behave like the CLI's: block until the 1st, clear
/// itself after the reset, and match a login even when the key differs.
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/models/account.dart';
import 'package:km_app/services/quota_store.dart';

import 'support/fakes.dart';

void main() {
  late Directory dir;
  late FakeClock clock;
  late QuotaStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('km-quota-test');
    clock = FakeClock(DateTime.utc(2026, 12, 17, 9));
    store = QuotaStore.inDirectory(dir.path, clock);
  });

  tearDown(() async {
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  });

  test('a quota block lasts until the first of next month', () async {
    await store.markBlocked('mapi299', '402 no quota', account: 'mapi299');

    expect(store.blockedUntil('mapi299'), '2027-01-01');
    expect(store.entry('mapi299')!.blocked, isTrue);
    expect(store.nextReset, '2027-01-01');

    final json = jsonDecode(await File('${dir.path}/codespaces-quota.json')
        .readAsString()) as Map<String, dynamic>;
    expect(json['mapi299']['until'], '2027-01-01');
    expect(json['mapi299']['quota'], 'blocked');

    // The GUI's CSV is rewritten in the same pass.
    final csv = await File('${dir.path}/codespaces-quota.csv').readAsString();
    expect(csv, contains('profile,brave_profile,github_account'));
    expect(csv, contains('mapi299'));
    expect(csv, contains('blocked'));
  });

  test('an expired block is cleared in memory on the reset day', () async {
    await store.markBlocked('acc', 'quota');

    clock.set(DateTime.utc(2027, 1, 2, 10));
    expect(store.blockedUntil('acc'), '');
    expect(store.entry('acc')!.blocked, isFalse);
    expect(store.entry('acc')!.quota, 'unknown');
  });

  test('the GitHub login is checked when the key is not in the journal',
      () async {
    await store.markBlocked('mapi299', 'quota');
    const account = Account(key: 'Profile 4', token: 't', login: 'mapi299');

    expect(store.accountBlocked(account), '2027-01-01');
    expect(store.nextReset, '2027-01-01');
    expect(store.blocked.length, 1);
  });

  test('markOk clears the block and keeps the account name', () async {
    await store.markBlocked('acc', 'quota', account: 'mapi299');
    await store.markOk('acc', account: 'mapi299');

    expect(store.blockedUntil('acc'), '');
    expect(store.entry('acc')!.quota, 'ok');
    expect(store.entry('acc')!.until, '');
    expect(store.entry('acc')!.account, 'mapi299');
  });

  test('touch records a scan without changing the block', () async {
    store = QuotaStore.inDirectory(dir.path, clock);
    await store.touch('acc', account: 'mapi299', quota: 'ok');
    expect(store.entry('acc')!.quota, 'ok');
    expect(store.blockedUntil('acc'), '');
  });

  test('reads the CSV when the JSON is missing', () async {
    await File('${dir.path}/codespaces-quota.csv').writeAsString(
      'profile,brave_profile,github_account,codespace_quota,checked_at,'
      'skip_until,note\n'
      'Profile 5,,mapi300,blocked,2026-12-01 10:00:00 UTC,2027-01-01,402\n',
    );

    await store.load();

    expect(store.entries, hasLength(1));
    expect(store.blockedUntil('Profile 5'), '2027-01-01');
    expect(store.entry('Profile 5')!.account, 'mapi300');
    expect(store.entry('Profile 5')!.note, '402');
  });

  test('a broken JSON file does not destroy the CSV fallback', () async {
    await File('${dir.path}/codespaces-quota.json').writeAsString('{oops');
    await store.load();

    expect(store.loadError, contains('could not read'));
    expect(store.isEmpty, isTrue);
  });
}
