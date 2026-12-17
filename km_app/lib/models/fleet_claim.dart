/// A fleet row this KM instance has claimed for the current run.
library;

import 'account.dart';
import 'fleet_row.dart';

class FleetClaim {
  const FleetClaim({required this.row});

  final FleetRow row;

  String get id => row.id;

  /// The token-file / log key: the login, or the row id when it is empty.
  String get key => row.login.isEmpty ? row.id : row.login;

  /// The pipeline sees an ordinary [Account]; the claim only adds the link back
  /// to the shared row.
  Account get account => row.toAccount();

  FleetClaim withRow(FleetRow next) => FleetClaim(row: next);
}
