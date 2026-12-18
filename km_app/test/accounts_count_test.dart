/// The "out of quota" counter must only count parked rows, not accounts a
/// run currently holds or suspended tokens.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/controllers/accounts_controller.dart';
import 'package:km_app/controllers/logs_controller.dart';
import 'package:km_app/models/app_settings.dart';
import 'package:km_app/models/appwrite_config.dart';
import 'package:km_app/models/fleet_row.dart';
import 'package:km_app/models/fleet_status.dart';
import 'package:km_app/services/fleet_ledger.dart';
import 'package:km_app/services/quota_store.dart';
import 'package:km_app/services/token_store.dart';

import 'support/fakes.dart';
import 'support/memory_fleet_source.dart';

const config = AppwriteConfig(
  endpoint: 'https://cloud.appwrite.io/v1',
  projectId: 'proj',
  apiKey: 'key',
  databaseId: 'git_token',
  collectionId: 'github_accounts',
);

void main() {
  test('out of quota counts parked rows, not rows held by a run', () async {
    final dir = await Directory.systemTemp.createTemp('km-counts');
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });
    final clock = FakeClock();
    final source = MemoryFleetSource([
      FleetRow(id: 'ready1', login: 'ready1', token: 'ghp_1'),
      FleetRow(
        id: 'busy1',
        login: 'busy1',
        token: 'ghp_2',
        status: FleetStatus.active,
        claimedBy: 'OTHER-PC',
        claimedAt: clock.nowUtc(),
      ),
      FleetRow(
        id: 'empty1',
        login: 'empty1',
        token: 'ghp_3',
        quotaAvailable: false,
        resetAt: DateTime.utc(2027, 1, 1),
      ),
      const FleetRow(
        id: 'dead1',
        login: 'dead1',
        token: 'ghp_4',
        status: FleetStatus.suspended,
      ),
    ]);
    final ledger = FleetLedger(
      source: source,
      clock: clock,
      log: (_) {},
      machine: 'DESKTOP-1',
    );
    final accounts = AccountsController(
      api: FakeApi(),
      tokenStore: TokenStore(
        file: File('${dir.path}${Platform.pathSeparator}tokens.json'),
        clock: clock,
      ),
      ledger: ledger,
      quota: QuotaStore.inDirectory(dir.path, clock),
      logs: LogsController(clock: clock),
    )..setSource(AccountSourceKind.appwrite);

    await accounts.fetchAppwrite(config);

    expect(accounts.active, hasLength(4));
    expect(accounts.eligible.map((item) => item.login), ['ready1']);
    expect(accounts.blockedCount, 3, reason: 'in use + quota + suspended');
    expect(accounts.outOfQuotaCount, 1, reason: 'only quota = no');
    expect(accounts.fleetResetLabel, '2027-01-01');
  });
}
