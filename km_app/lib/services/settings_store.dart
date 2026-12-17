/// Load and save the user's settings.
library;

import 'dart:convert';
import 'dart:io';

import '../models/app_settings.dart';

class SettingsStore {
  SettingsStore({required this.file});

  final File file;

  Future<AppSettings> load() async {
    try {
      if (!await file.exists()) {
        return const AppSettings();
      }
      final text = await file.readAsString();
      final data = jsonDecode(text);
      if (data is Map<String, dynamic>) {
        return AppSettings.fromJson(data);
      }
      if (data is Map) {
        return AppSettings.fromJson(Map<String, dynamic>.from(data));
      }
    } on Object {
      // A corrupt settings file must not stop the app; defaults are safe.
    }
    return const AppSettings();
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
