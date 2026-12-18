// End-to-end check of the fleet path against the real Appwrite project, using
// the app's own classes: read the table, listen with Realtime, claim one row
// through a transaction, release it, and confirm the events arrived.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:km_app/core/clock.dart';
import 'package:km_app/models/app_settings.dart';
import 'package:km_app/models/fleet_outcome.dart';
import 'package:km_app/services/appwrite_session.dart';
import 'package:km_app/services/appwrite_source.dart';
import 'package:km_app/services/fleet_ledger.dart';
import 'package:km_app/services/fleet_realtime.dart';
import 'package:km_app/services/tls_service.dart';

Future<void> main() async {
  final settingsFile = File(
    '${Platform.environment['APPDATA']}\\km_app\\settings.json',
  );
  final settings = AppSettings.fromJson(
    Map<String, dynamic>.from(
      jsonDecode(settingsFile.readAsStringSync()) as Map,
    ),
  );
  if (!settings.liveReady) {
    stdout.writeln(
      'settings.json needs liveUpdates, fleetEmail and fleetPassword '
      '(Settings, Fleet identity)',
    );
    exit(1);
  }

  final config = settings.appwrite;
  final tls = TlsService(
    insecure: settings.insecure,
    caBundlePath: settings.caBundle,
  );
  final source = AppwriteSource(tls: tls);
  final machine = 'live-check';

  stdout.writeln('endpoint ${config.normalizedEndpoint}');
  final before = await source.fetch(config);
  stdout.writeln(
    'read ${before.rows.length} of ${before.total} rows: '
    '${before.ready.length} ready, ${before.inUse.length} in use, '
    '${before.outOfQuota.length} out of quota, '
    '${before.suspended.length} suspended',
  );

  final realtime = FleetRealtime(
    config: config,
    session: AppwriteSession(tls: tls),
    email: settings.fleetEmail,
    password: settings.fleetPassword,
    log: (line) => stdout.writeln('  $line'),
  );
  final events = <String>[];
  final subscription = realtime.events.listen(
    (event) => events.add('${event.kind.name}:${event.id}'),
  );
  realtime.start();
  final connectDeadline = DateTime.now().add(const Duration(seconds: 20));
  while (!realtime.connected && DateTime.now().isBefore(connectDeadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  stdout.writeln('realtime connected: ${realtime.connected}');
  if (!realtime.connected) {
    await realtime.stop();
    await subscription.cancel();
    exit(1);
  }

  final ledger = FleetLedger(
    source: source,
    clock: const SystemClock(),
    log: (line) => stdout.writeln(line),
    machine: machine,
    staleAfter: const Duration(hours: 4),
  );
  final acquired = await ledger.acquire(config, limit: 1);
  if (acquired.claims.isEmpty) {
    stdout.writeln('no free row to claim');
    await realtime.stop();
    await subscription.cancel();
    exit(1);
  }
  final claim = acquired.claims.single;
  stdout.writeln('claimed ${claim.key} as $machine');

  await _waitFor(() => events.any((item) => item.endsWith(':${claim.id}')), 15);
  stdout.writeln('events after the claim: $events');
  final claimedEvent = events.any((item) => item.endsWith(':${claim.id}'));

  await ledger.release(
    config,
    claim,
    FleetOutcome.stopped,
    detail: 'realtime live check',
  );
  await _waitFor(
    () => events.where((item) => item.endsWith(':${claim.id}')).length >= 2,
    15,
  );
  stdout.writeln('events after the release: $events');

  final after = await source.getRow(config, claim.id);
  stdout.writeln(
    'stored: status ${after?.status.label}, claimedBy '
    '"${after?.claimedBy}", note "${after?.lastResult}"',
  );

  final second = await source.fetch(config);
  stdout.writeln(
    're-read: ${second.ready.length} ready, ${second.inUse.length} in use',
  );

  await realtime.stop();
  await subscription.cancel();

  final ok = claimedEvent &&
      events.where((item) => item.endsWith(':${claim.id}')).length >= 2 &&
      after != null &&
      after.claimedBy.isEmpty &&
      after.status.wire == 'inactive';
  stdout.writeln(ok ? 'OK: claim, realtime and release all work' : 'FAILED');
  exit(ok ? 0 : 1);
}

Future<void> _waitFor(bool Function() check, int seconds) async {
  final deadline = DateTime.now().add(Duration(seconds: seconds));
  while (!check() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}
