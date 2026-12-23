/// The per-account timer and stop services: timers fire independently and stop
/// only the account they belong to, with that account's token.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/models/account.dart';
import 'package:km_app/services/codespace_stop_service.dart';
import 'package:km_app/services/codespace_timer_service.dart';

import 'support/fakes.dart';
import 'support/manual_timers.dart';

void main() {
  const accountA = Account(key: 'a', token: 'ghp_a', login: 'a');
  const accountB = Account(key: 'b', token: 'ghp_b', login: 'b');

  group('CodespaceTimerService', () {
    test('schedules one independent timer per account', () async {
      final clock = FakeClock(DateTime.utc(2026, 12, 17, 9));
      final timers = ManualTimers();
      final log = <String>[];
      final fired = <String>[];
      final service = CodespaceTimerService(
        clock: clock,
        log: log.add,
        timerFactory: timers.create,
      );

      service.schedule(
        id: 'a',
        account: accountA,
        codespace: 'cs-a',
        due: DateTime.utc(2026, 12, 17, 9, 40),
        onExpired: () async => fired.add('a'),
      );
      service.schedule(
        id: 'b',
        account: accountB,
        codespace: 'cs-b',
        due: DateTime.utc(2026, 12, 17, 9, 45),
        onExpired: () async => fired.add('b'),
      );

      expect(service.pending, 2);
      expect(timers.items.map((item) => item.duration), [
        const Duration(minutes: 40),
        const Duration(minutes: 45),
      ]);
      expect(log.any((line) => line.contains('codespace timer set')), isTrue);

      var idle = false;
      final waiter = service.waitForIdle().then((_) => idle = true);
      await Future<void>.delayed(Duration.zero);
      expect(idle, isFalse);

      timers.fire(duration: const Duration(minutes: 45));
      await Future<void>.delayed(Duration.zero);
      expect(fired, ['b']);
      expect(service.pending, 1);
      expect(idle, isFalse);

      timers.fire(duration: const Duration(minutes: 40));
      await waiter;
      expect(fired, ['b', 'a']);
      expect(service.pending, 0);
      expect(idle, isTrue);
    });

    test('rescheduling the same id replaces the old timer', () async {
      final clock = FakeClock(DateTime.utc(2026, 12, 17, 9));
      final timers = ManualTimers();
      final fired = <String>[];
      final service = CodespaceTimerService(
        clock: clock,
        log: (_) {},
        timerFactory: timers.create,
      );

      service.schedule(
        id: 'a',
        account: accountA,
        codespace: 'cs-a',
        due: DateTime.utc(2026, 12, 17, 9, 40),
        onExpired: () async => fired.add('old'),
      );
      service.schedule(
        id: 'a',
        account: accountA,
        codespace: 'cs-a',
        due: DateTime.utc(2026, 12, 17, 9, 35),
        onExpired: () async => fired.add('new'),
      );

      expect(service.pending, 1);
      expect(timers.items.first.timer.isActive, isFalse);
      timers.fire(duration: const Duration(minutes: 40));
      await Future<void>.delayed(Duration.zero);
      expect(fired, isEmpty);
      timers.fire(duration: const Duration(minutes: 35));
      await service.waitForIdle();
      expect(fired, ['new']);
    });

    test('cancelAll clears waiting timers and releases waitForIdle', () async {
      final clock = FakeClock(DateTime.utc(2026, 12, 17, 9));
      final timers = ManualTimers();
      final fired = <String>[];
      final service = CodespaceTimerService(
        clock: clock,
        log: (_) {},
        timerFactory: timers.create,
      );
      service.schedule(
        id: 'a',
        account: accountA,
        codespace: 'cs-a',
        due: DateTime.utc(2026, 12, 17, 9, 40),
        onExpired: () async => fired.add('a'),
      );
      final waiter = service.waitForIdle();
      service.cancelAll();
      await waiter;
      expect(service.pending, 0);
      expect(fired, isEmpty);
      expect(timers.items.single.timer.isActive, isFalse);
    });
  });

  group('CodespaceStopService', () {
    test('stops the account codespace with its own token', () async {
      final api = FakeApi(current: codespace(name: 'cs-a'));
      final service = CodespaceStopService(api: api);

      final result = await service.stop(accountA, 'cs-a');

      expect(result.ok, isTrue);
      expect(result.attempts, 1);
      expect(api.stopCalls, [(token: 'ghp_a', name: 'cs-a')]);
    });

    test('retries a failed stop without touching another account', () async {
      final api = FakeApi(current: codespace(name: 'cs-a'))..stopFailures = 2;
      final waits = <Duration>[];
      final log = <String>[];
      final service = CodespaceStopService(
        api: api,
        maxAttempts: 3,
        retryDelay: const Duration(seconds: 5),
        wait: (duration) async => waits.add(duration),
      );

      final result = await service.stop(accountB, 'cs-b', log: log.add);

      expect(result.ok, isTrue);
      expect(result.attempts, 3);
      expect(api.stopCalls, [
        (token: 'ghp_b', name: 'cs-b'),
        (token: 'ghp_b', name: 'cs-b'),
        (token: 'ghp_b', name: 'cs-b'),
      ]);
      expect(waits, [
        const Duration(seconds: 5),
        const Duration(seconds: 5),
      ]);
      expect(log.any((line) => line.contains('retrying')), isTrue);
    });

    test('reports a failure after all attempts', () async {
      final api = FakeApi()..stopFailures = 5;
      final service = CodespaceStopService(
        api: api,
        maxAttempts: 2,
        wait: (_) async {},
      );

      final result = await service.stop(accountA, 'cs-a');

      expect(result.ok, isFalse);
      expect(result.attempts, 2);
      expect(result.error, contains('stop failed'));
    });
  });
}
