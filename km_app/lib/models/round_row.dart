/// One line of the round report: everything that happened to one account.
library;

import '../core/clock.dart';
import 'codespace_state.dart';
import 'outcome.dart';

class AccountRoundRow {
  AccountRoundRow({
    required this.key,
    required this.login,
    this.codespace = '',
    this.state = CodespaceState.unknown,
    this.url = '',
    this.checks = 0,
    this.deploys = 0,
    this.failures = 0,
    this.stops = 0,
    this.skipped = 0,
    this.readErrors = 0,
    this.left = 0,
    this.quota = '',
    this.suspended = false,
    this.next,
    this.error = '',
    this.endless = true,
  });

  final String key;
  final String login;
  String codespace;
  CodespaceState state;
  String url;
  int checks;
  int deploys;
  int failures;
  int stops;
  int skipped;
  int readErrors;
  int left;
  String quota;

  /// GitHub rejected the token during the round; the row is parked.
  bool suspended;
  DateTime? next;
  String error;
  bool endless;

  /// The `result` column, ported from `_round_result()`.
  String get result {
    if (suspended) {
      return 'suspended, dropped';
    }
    if (quota.isNotEmpty) {
      return 'quota used up, dropped';
    }
    if (next != null) {
      return 'deployed, next ${formatClock(next!.toLocal())}';
    }
    if (deploys > 0) {
      return endless ? 'deployed, no new timer' : 'deployed';
    }
    if (left > 0) {
      return 'still running, left alone';
    }
    if (skipped > 0) {
      return 'dropped (${state.raw == 'unknown' ? 'dead' : state.label})';
    }
    if (readErrors > 0) {
      return 'could not read it';
    }
    if (failures > 0) {
      return 'FAILED';
    }
    if (stops > 0) {
      return 'stopped, not restarted';
    }
    return '-';
  }

  void merge(CheckOutcome outcome, {bool endless = true}) {
    checks += 1;
    this.endless = endless;
    if (outcome.codespace.isNotEmpty) {
      codespace = outcome.codespace;
    }
    if (outcome.state != CodespaceState.unknown) {
      state = outcome.state;
    }
    next = outcome.next;
    deploys += outcome.deploys;
    failures += outcome.failures;
    stops += outcome.stops;
    if (outcome.skipped) {
      skipped += 1;
    }
    if (outcome.readError) {
      readErrors += 1;
    }
    left += outcome.left;
    if (outcome.quota) {
      quota = 'used up';
    }
    if (outcome.suspended) {
      suspended = true;
    }
    if (outcome.error.isNotEmpty) {
      error = outcome.error;
    }
  }
}
