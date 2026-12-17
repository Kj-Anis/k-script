/// The parallel pool: never more than N workers, starts spaced by the gap,
/// events in completion order, cancellation at a start boundary.
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/core/cancellation.dart';
import 'package:km_app/core/errors.dart';
import 'package:km_app/core/pool.dart';
import 'package:km_app/models/gap.dart';

import 'support/fakes.dart';

void main() {
  test('starts at most three jobs, spaced by the gap, and yields every event',
      () async {
    final started = <int>[];
    final completed = <int>[];
    final starts = <DateTime>[];
    final clock = FakeClock();
    final runtime = fakeRuntime(clock: clock);
    final completers = List.generate(7, (_) => Completer<int>());

    final stream = runPool<int>(
      [
        for (var index = 0; index < 7; index++)
          () {
            started.add(index);
            starts.add(clock.nowUtc());
            return completers[index].future.then((value) {
              completed.add(index);
              return value;
            });
          },
      ],
      workers: 3,
      gap: const Gap(30, 60),
      runtime: runtime,
    );

    final events = <PoolEvent<int>>[];
    final subscription = stream.listen(events.add);

    await Future<void>.delayed(Duration.zero);
    expect(started, hasLength(3), reason: 'three workers, no more');

    // Finish them in reverse order; events must follow completion order.
    completers[2].complete(2);
    await Future<void>.delayed(Duration.zero);
    completers[1].complete(1);
    await Future<void>.delayed(Duration.zero);
    completers[0].complete(0);
    await Future<void>.delayed(Duration.zero);

    expect(started, hasLength(6), reason: 'each completion frees a slot');

    for (var index = 3; index < 7; index++) {
      completers[index].complete(index);
    }
    await subscription.asFuture<void>();
    await Future<void>.delayed(Duration.zero);

    expect(events, hasLength(7));
    expect(events.map((event) => event.index).toSet(), {0, 1, 2, 3, 4, 5, 6});
    expect(events.take(3).map((event) => event.index), [2, 1, 0]);
    expect(events.every((event) => !event.isError), isTrue);
    expect(completed, hasLength(7));

    for (var index = 1; index < starts.length; index++) {
      final delta = starts[index].difference(starts[index - 1]).inSeconds;
      expect(delta, greaterThanOrEqualTo(29), reason: 'gap between starts');
    }
  });

  test('one worker runs jobs strictly in order without waiting', () async {
    final runtime = fakeRuntime();
    final events = await runPool<String>(
      [
        () async => 'a',
        () async => 'b',
        () async => 'c',
      ],
      workers: 1,
      gap: const Gap(30, 60),
      runtime: runtime,
    ).toList();

    expect(events.map((event) => event.value), ['a', 'b', 'c']);
    expect(runtime.clock.nowUtc(), DateTime.utc(2026, 12, 17, 9),
        reason: 'a single worker never waits');
  });

  test('a throwing job becomes a failed event, not an exception', () async {
    final events = await runPool<int>(
      [
        () async => 1,
        () async => throw StateError('boom'),
        () async => 3,
      ],
      workers: 1,
      gap: Gap.zero,
      runtime: fakeRuntime(),
    ).toList();

    expect(events, hasLength(3));
    expect(events[1].isError, isTrue);
    expect(events[1].error, isA<StateError>());
    expect(events[2].value, 3);
  });

  test('cancellation stops the pool at the next start', () async {
    final token = CancellationToken();
    final runtime = fakeRuntime(cancellation: token);
    token.cancel();

    await expectLater(
      runPool<int>(
        [() async => 1],
        workers: 1,
        gap: Gap.zero,
        runtime: runtime,
      ).toList(),
      throwsA(isA<CancelledException>()),
    );
  });
}
