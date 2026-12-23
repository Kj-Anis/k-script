/// Model behaviour: gaps, progress labels, round-result wording and formatting.
library;

import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/core/clock.dart';
import 'package:km_app/core/errors.dart';
import 'package:km_app/core/format.dart';
import 'package:km_app/models/codespace_state.dart';
import 'package:km_app/models/gap.dart';
import 'package:km_app/models/outcome.dart';
import 'package:km_app/models/pipeline_config.dart';
import 'package:km_app/models/round_row.dart';
import 'package:km_app/models/run_progress.dart';

void main() {
  group('Gap', () {
    test('parses seconds and ranges', () {
      expect(Gap.parse('30').low, 30);
      expect(Gap.parse('30').high, 30);
      expect(Gap.parse('30-60').low, 30);
      expect(Gap.parse('30-60').high, 60);
      expect(Gap.parse(' 45 : 90 ').high, 90);
    });

    test('rejects nonsense and inverted ranges', () {
      expect(() => Gap.parse('abc'), throwsFormatException);
      expect(() => Gap.parse('60-30'), throwsFormatException);
      expect(() => Gap.parse('-5'), throwsFormatException);
    });

    test('keeps a single value in its JSON form', () {
      expect(Gap.parse('30').toJson(), '30.0');
      expect(Gap.parse('30-60').toJson(), '30.0-60.0');
      expect(Gap.fromJson('30-60').label, '30s-60s');
      expect(Gap.fromJson('junk'), Gap.defaultParallel);
    });

    test('pick stays inside the range', () {
      for (var index = 0; index < 50; index++) {
        final value = const Gap(30, 60).pick(_fixedRandom(index));
        expect(value, inInclusiveRange(30, 60));
      }
    });
  });

  group('formatting', () {
    test('masks a token without hiding its kind', () {
      expect(maskToken(''), '-');
      expect(maskToken('ghp_abcdefghijklmnop'), 'ghp_abcdefgh...(${20} chars)');
      expect(maskToken('short'), 'short...(${5} chars)');
    });

    test('pluralises', () {
      expect(plural(1, 'account'), '1 account');
      expect(plural(3, 'account'), '3 accounts');
      expect(plural(2, 'entry', 'entries'), '2 entries');
    });

    test('rounds numbers for the interface', () {
      expect(number(60), '60');
      expect(number(10.5), '10.5');
    });
  });

  group('clock', () {
    test('the quota reset is the first of the next month', () {
      expect(nextQuotaReset(DateTime.utc(2026, 12, 17)), '2027-01-01');
      expect(nextQuotaReset(DateTime.utc(2026, 1, 31)), '2026-02-01');
      expect(nextQuotaReset(DateTime.utc(2026, 6, 1)), '2026-07-01');
    });

    test('formats stamps and HTTP dates', () {
      expect(formatDate(DateTime.utc(2026, 1, 5)), '2026-01-05');
      expect(formatStamp(DateTime.utc(2026, 1, 5, 4, 3, 2)),
          '2026-01-05 04:03:02 UTC');
      expect(
        parseHttpDate('Wed, 21 Oct 2015 07:28:00 GMT'),
        DateTime.utc(2015, 10, 21, 7, 28),
      );
      expect(parseHttpDate('not a date'), isNull);
      expect(parseHttpDate(null), isNull);
    });
  });

  group('errors', () {
    test('402 always counts as quota', () {
      expect(isQuotaError(const ApiError(402, '/x', 'nope')), isTrue);
    });

    test('the CLI texts still count as quota', () {
      expect(
        isQuotaError(const ApiError(
          403,
          '/x',
          'You are out of monthly free usage for Codespaces',
        )),
        isTrue,
      );
      expect(
        isQuotaError(const ApiError(403, '/x', 'bad credentials')),
        isFalse,
      );
      expect(isQuotaError(StateError('quota')), isFalse);
    });

    test('TLS help mentions a CA bundle for a verify failure', () {
      expect(
        tlsHelp('CERTIFICATE_VERIFY_FAILED'),
        contains('PEM bundle'),
      );
      expect(tlsHelp('connection reset'), 'connection reset');
    });
  });

  group('PipelineConfig', () {
    test('the defaults are valid and mirror the CLI', () {
      const config = PipelineConfig();
      expect(config.validate(), isEmpty);
      expect(config.repo, 'github/codespaces-jupyter');
      expect(config.port, 6080);
      expect(config.parallel, 3);
      expect(config.gap.low, 30);
      expect(config.gap.high, 60);
      expect(config.retries, 1);
      expect(config.stopDelayMinutes, 40);
      expect(config.stopBreakMinutes, 10);
      expect(config.accountLimit, 200);
    });

    test('an old saved 60-minute timer migrates to the 40-minute default', () {
      final restored = PipelineConfig.fromJson({
        'repo': 'o/r',
        'stopDelayMinutes': 60,
      });
      expect(restored.stopDelayMinutes, 40);

      final chosen = PipelineConfig.fromJson({
        'timerVersion': 2,
        'repo': 'o/r',
        'stopDelayMinutes': 60,
      });
      expect(chosen.stopDelayMinutes, 60, reason: 'new explicit setting kept');
    });

    test('a saved file without the account count gets the default 200', () {
      final restored = PipelineConfig.fromJson({'repo': 'o/r'});
      expect(restored.accountLimit, 200);
      expect(
        PipelineConfig.fromJson({'accountLimit': 0}).accountLimit,
        0,
        reason: '0 still means every eligible account',
      );
    });

    test('the deploy command interpolates the worker', () {
      expect(
        const PipelineConfig().deployCommand,
        'CPU_PERCENT=75 WORKER=codespaces bash deploy-kryptex.sh',
      );
      expect(
        const PipelineConfig(worker: 'fleet-2').deployCommand,
        contains('WORKER=fleet-2'),
      );
      expect(
        const PipelineConfig(deploy: 'bash mine.sh').deployCommand,
        'bash mine.sh',
      );
    });

    test('validate catches the contradictions', () {
      expect(
        const PipelineConfig(parallel: 0).validate(),
        anyElement(contains('parallel must be at least 1')),
      );
      expect(
        const PipelineConfig(keepaliveMinutes: 5).validate(),
        isEmpty,
        reason: 'keepalive also works during the session-hour cycle',
      );
      expect(
        const PipelineConfig(keepaliveMinutes: 70).validate(),
        anyElement(contains('keepalive must be shorter than the codespace timer')),
      );
      expect(
        const PipelineConfig(refresh: true, noStop: true).validate(),
        anyElement(
          contains('refresh and "leave running" contradict each other'),
        ),
      );
      expect(
        const PipelineConfig(repo: 'nope').validate(),
        anyElement(contains('repository must look like owner/name')),
      );
      expect(
        const PipelineConfig(worker: 'bad worker!').validate(),
        anyElement(
          contains('worker must be letters, digits, dot, dash or underscore'),
        ),
      );
    });

    test('JSON keeps the gap, the durations and the account limit', () {
      const config = PipelineConfig(
        repo: 'o/r',
        gap: Gap(15, 45),
        stopDelayMinutes: 55,
        retries: 2,
        retryDelay: Duration(seconds: 7),
        accountLimit: 12,
        noStop: true,
        keepaliveMinutes: 5,
      );
      final restored = PipelineConfig.fromJson(config.toJson());

      expect(restored.repo, 'o/r');
      expect(restored.gap.low, 15);
      expect(restored.gap.high, 45);
      expect(restored.stopDelayMinutes, 55);
      expect(restored.retries, 2);
      expect(restored.retryDelay, const Duration(seconds: 7));
      expect(restored.accountLimit, 12);
      expect(restored.noStop, isTrue);
      expect(restored.keepaliveMinutes, 5);
    });
  });

  group('RunProgress', () {
    test('computes the label and the fraction', () {
      const progress = RunProgress(total: 12, done: 3);
      expect(progress.label, '[3/12]');
      expect(progress.remaining, 9);
      expect(progress.fraction, closeTo(0.25, 0.0001));
      expect(progress.isActive, isFalse);
    });

    test('a zero total never divides by zero', () {
      expect(const RunProgress().fraction, 0);
    });
  });

  group('AccountRoundRow', () {
    AccountRoundRow row() => AccountRoundRow(key: 'k', login: 'login');

    test('reports a deployed row with its next check', () {
      final item = row()
        ..merge(CheckOutcome(
          name: 'cs1',
          state: CodespaceState.available,
          deploys: 1,
          next: DateTime.utc(2026, 12, 17, 10, 30),
        ));
      expect(item.checks, 1);
      expect(item.codespace, 'cs1');
      expect(item.result, startsWith('deployed, next '));
    });

    test('reports quota, left alone, skipped and read errors', () {
      expect(
        (row()..merge(CheckOutcome(name: 'cs', quota: true))).result,
        'quota used up, dropped',
      );
      expect(
        (row()..merge(CheckOutcome(name: 'cs', left: 1))).result,
        'still running, left alone',
      );
      expect(
        (row()
              ..merge(CheckOutcome(
                name: 'cs',
                state: CodespaceState.failed,
                skipped: true,
              )))
            .result,
        'dropped (failed)',
      );
      expect(
        (row()..merge(CheckOutcome(name: 'cs', readError: true))).result,
        'could not read it',
      );
    });

    test('a plain failure wins over an empty row', () {
      final item = row()..merge(CheckOutcome(name: 'cs', failures: 1));
      expect(item.result, 'FAILED');
    });
  });
}

/// Deterministic stand-in for the random gap picker.
Random _fixedRandom(int seed) => Random(seed);
