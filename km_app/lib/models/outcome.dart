/// The counters one check or refresh reports back to the round.
library;

import 'codespace_state.dart';

class CheckOutcome {
  CheckOutcome({
    required this.name,
    this.ok = true,
    String? codespace,
    this.state = CodespaceState.unknown,
    this.next,
    this.deploys = 0,
    this.failures = 0,
    this.stops = 0,
    this.skipped = false,
    this.readError = false,
    this.quota = false,
    this.suspended = false,
    this.left = 0,
    this.error = '',
  }) : codespace = codespace ?? name;

  final String name;
  bool ok;
  String codespace;
  CodespaceState state;
  DateTime? next;
  int deploys;
  int failures;
  int stops;
  bool skipped;
  bool readError;
  bool quota;

  /// GitHub no longer accepts the token: the account is parked, not retried.
  bool suspended;
  int left;
  String error;
}
