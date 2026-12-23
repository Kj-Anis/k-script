/// Claiming rows must update the dashboard counters immediately, and an older
/// in-flight fetch must not overwrite the live snapshot with pre-claim rows.
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/controllers/accounts_controller.dart';
import 'package:km_app/controllers/logs_controller.dart';
import 'package:km_app/models/app_settings.dart';
import 'package:km_app/models/fleet_row.dart';
import 'package:km_app/models/fleet_snapshot.dart';
import 'package:km_app/models/turso_config.dart';
import 'package:km_app/services/fleet_ledger.dart';
import 'package:km_app/services/quota_store.dart';
import 'package:km_app/services/token_store.dart';

import 'support/fakes.dart';
import 'support/memory_fleet_source.dart';

const config = TursoConfig(databaseUrl: 'libsql://test', authToken: 'token');

class GatedFleetSource extends MemoryFleetSource {
  GatedFleetSource(super.rows);

  bool blockNext = false;
  bool waiting = false;
  Completer<void> gate = Completer<void>();

  @override
  Future<FleetSnapshot> fetch(TursoConfig config, {String? status}) async {
    final snapshot = await super.fetch(config, status: status);
    if (blockNext) {
      blockNext = false;
      waiting = true;
      final captured = FleetSnapshot(
        rows: List<FleetRow>.from(snapshot.rows),
        total: snapshot.total,
      );
      await gate.future;
      return captured;
    }
    return snapshot;
  }
}

Future<({
  AccountsController accounts,
  FleetLedger ledger,
  GatedFleetSource source,
  Directory dir,
})> buildEnv(List<FleetRow> rows) async {
  final dir = await Directory.systemTemp.createTemp('km-claim-counter');
  final clock = FakeClock();
  final source = GatedFleetSource(rows);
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
  )..setSource(AccountSourceKind.turso);
  await accounts.fetchFleet(config);
  return (accounts: accounts, ledger: ledger, source: source, dir: dir);
}

FleetRow row(String id) => FleetRow(id: id, login: id, token: 'ghp_$id');

void main() {
  test('claimed rows immediately leave free/ready counters', () async {
    final setup = await buildEnv([for (var i = 0; i < 5; i++) row('acc$i')]);
    addTearDown(() async {
      if (await setup.dir.exists()) {
        await setup.dir.delete(recursive: true);
      }
    });
    final accounts = setup.accounts;
    expect(accounts.fleet.ready.length, 5);
    expect(accounts.eligible.length, 5);

    final acquired = await setup.ledger.acquire(config, limit: 3);
    expect(acquired.claims, hasLength(3));

    accounts.applyClaims(acquired.claims);

    expect(accounts.fleet.ready.length, 2);
    expect(accounts.fleet.inUse.length, 3);
    expect(accounts.eligible.length, 2);
    expect(accounts.blockedCount, 3);
    expect(accounts.fleetAccounts, hasLength(5));
  });

  test('an older in-flight fetch cannot restore pre-claim counters', () async {
    final setup = await buildEnv([for (var i = 0; i < 5; i++) row('acc$i')]);
    addTearDown(() async {
      if (await setup.dir.exists()) {
        await setup.dir.delete(recursive: true);
      }
    });
    final accounts = setup.accounts;
    final source = setup.source;

    source.blockNext = true;
    final slowFetch = accounts.fetchFleet(config);
    while (!source.waiting) {
      await Future<void>.delayed(Duration.zero);
    }

    final acquired = await setup.ledger.acquire(config, limit: 2);
    accounts.applyClaims(acquired.claims);
    expect(accounts.fleet.ready.length, 3);
    expect(accounts.fleet.inUse.length, 2);

    source.gate.complete();
    await slowFetch;

    expect(
      accounts.fleet.ready.length,
      3,
      reason: 'the stale pre-claim snapshot was ignored',
    );
    expect(accounts.fleet.inUse.length, 2);
    expect(accounts.eligible.length, 3);
  });
}

