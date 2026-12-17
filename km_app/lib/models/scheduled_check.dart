/// One entry of the recycling queue: `due = enteredAt + stopDelay`.
library;

import '../models/account.dart';

class ScheduledCheck {
  const ScheduledCheck({
    required this.due,
    required this.codespace,
    required this.account,
  });

  final DateTime due;
  final String codespace;
  final Account account;

  bool isDue(DateTime now) => !due.isAfter(now);

  Duration remaining(DateTime now) {
    final value = due.difference(now);
    return value.isNegative ? Duration.zero : value;
  }
}
