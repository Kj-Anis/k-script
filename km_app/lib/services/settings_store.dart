/// Load and save the user's settings.
///
/// Missing pieces fall back to [FleetDefaults.embedded], the connection the
/// release build was compiled with, so a fresh PC works out of the box.
library;

import 'dart:convert';
import 'dart:io';

import '../core/fleet_defaults.dart';
import '../models/app_settings.dart';

class SettingsStore {
  SettingsStore({required this.file, this.defaults = FleetDefaults.embedded});

  final File file;
  final FleetDefaults defaults;

  Future<AppSettings> load() async {
    try {
      if (!await file.exists()) {
        return defaults.fresh();
      }
      final text = await file.readAsString();
      final data = jsonDecode(text);
      if (data is Map<String, dynamic>) {
        return defaults.fill(AppSettings.fromJson(data));
      }
      if (data is Map) {
        return defaults.fill(AppSettings.fromJson(Map<String, dynamic>.from(data)));
      }
    } on Object {
      // A corrupt settings file must not stop the app; the build defaults are
      // still valid.
    }
    return defaults.fresh();
  }

  Future<void> save(AppSettings settings) async {
    await file.parent.create(recursive: true);
    final text = '${const JsonEncoder.withIndent('  ').convert(settings.toJson())}\n';
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    if (await file.exists()) {
      await file.delete();
    }
    await tmp.rename(file.path);
  }
}
