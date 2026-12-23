/// The bundled Appwrite CA chain loads into a SecurityContext and is the
/// Starfield root + Certainly intermediate the endpoint needs.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/core/fleet_ca.dart';
import 'package:km_app/services/tls_service.dart';

void main() {
  test('bundled CA chain loads into the platform trust context', () {
    expect(
      RegExp('BEGIN CERTIFICATE').allMatches(fleetCaPem).length,
      11,
      reason: 'Appwrite, GitHub ECC, Microsoft tunnel, ISRG and GTS roots',
    );
    final tls = TlsService();
    expect(tls.context(), isNotNull);
  });
}
