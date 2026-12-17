/// The result of looking for free accounts in the shared table.
library;

import '../models/fleet_claim.dart';

class FleetAcquisition {
  const FleetAcquisition({
    required this.claims,
    this.outOfQuota = 0,
    this.takenByOthers = 0,
    this.warnings = const [],
  });

  final List<FleetClaim> claims;

  /// Rows left alone because their monthly quota is used up.
  final int outOfQuota;

  /// Rows another KM instance already holds (or took while this one tried).
  final int takenByOthers;
  final List<String> warnings;

  bool get isEmpty => claims.isEmpty;
}
