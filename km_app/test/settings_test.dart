/// Preferences: the JSON round trip, and the rule for when live updates can
/// actually run.
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/models/app_settings.dart';
import 'package:km_app/models/appwrite_config.dart';

Map<String, dynamic> roundTrip(AppSettings settings) => Map<String, dynamic>.from(
  jsonDecode(jsonEncode(settings.toJson())) as Map,
);

const configured = AppwriteConfig(
  endpoint: 'https://sgp.cloud.appwrite.io/v1',
  projectId: '6b2030de001765bca40e',
  apiKey: 'key',
  databaseId: 'git_token',
  collectionId: 'github_accounts',
);

void main() {
  group('AppSettings', () {
    test('keeps the live update fields', () {
      final settings = AppSettings(
        liveUpdates: true,
        fleetEmail: 'km-fleet@example.com',
        fleetPassword: 'secret',
        machineName: 'DESKTOP-1',
        fleetStaleHours: 6,
      );

      final restored = AppSettings.fromJson(roundTrip(settings));

      expect(restored.liveUpdates, isTrue);
      expect(restored.fleetEmail, 'km-fleet@example.com');
      expect(restored.fleetPassword, 'secret');
      expect(restored.machineName, 'DESKTOP-1');
      expect(restored.fleetStaleHours, 6);
    });

    test('an older settings file means live updates off', () {
      final restored = AppSettings.fromJson({'theme': 'dark'});
      expect(restored.liveUpdates, isFalse);
      expect(restored.fleetEmail, isEmpty);
      expect(restored.liveReady, isFalse);
    });

    test('liveReady needs the toggle, a connection and a login', () {
      const base = AppSettings(liveUpdates: true, appwrite: configured);

      expect(base.liveReady, isFalse);
      expect(
        base.copyWith(fleetEmail: 'km-fleet@example.com').liveReady,
        isFalse,
        reason: 'the password is still missing',
      );
      expect(
        base
            .copyWith(
              fleetEmail: 'km-fleet@example.com',
              fleetPassword: 'secret',
            )
            .liveReady,
        isTrue,
      );
      expect(
        base
            .copyWith(
              liveUpdates: false,
              fleetEmail: 'km-fleet@example.com',
              fleetPassword: 'secret',
            )
            .liveReady,
        isFalse,
      );
      expect(
        base
            .copyWith(
              fleetEmail: 'km-fleet@example.com',
              fleetPassword: 'secret',
              appwrite: const AppwriteConfig(),
            )
            .liveReady,
        isFalse,
        reason: 'no Appwrite connection',
      );
    });
  });
}
