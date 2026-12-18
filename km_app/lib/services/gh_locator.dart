/// `gh` discovery, mirroring `find_gh()` in the CLI.
library;

import 'dart:io';

import '../core/constants.dart';
import '../core/paths.dart';

class GhLocator {
  GhLocator._();

  /// `--gh`, then `GH_BIN`/`GH_PATH`, then the copy bundled next to the app
  /// (`gh/gh.exe`), then PATH, then the usual system folders.
  static String? locate({String? explicit, String? executablePath}) {
    final direct = explicit?.trim();
    if (direct != null && direct.isNotEmpty) {
      final candidate = _asExecutable(direct);
      if (candidate != null) {
        return candidate;
      }
    }

    for (final variable in const ['GH_BIN', 'GH_PATH']) {
      final value = Platform.environment[variable]?.trim();
      if (value == null || value.isEmpty) {
        continue;
      }
      final candidate = _asExecutable(value);
      if (candidate != null) {
        return candidate;
      }
    }

    // The release build ships gh (with ssh) in a `gh` folder next to the exe.
    final appDir = File(executablePath ?? Platform.resolvedExecutable).parent;
    for (final folder in const ['gh', 'gh/bin', 'bin', '.']) {
      final candidate = _asExecutable(joinPath(appDir.path, folder));
      if (candidate != null) {
        return candidate;
      }
    }

    final path = Platform.environment['PATH'] ?? '';
    for (final folder in path.split(Platform.isWindows ? ';' : ':')) {
      final candidate = _asExecutable(folder);
      if (candidate != null) {
        return candidate;
      }
    }

    final homes = <String>[
      for (final name in const ['LOCALAPPDATA', 'PROGRAMFILES', 'PROGRAMFILES(X86)'])
        if ((Platform.environment[name] ?? '').isNotEmpty)
          Platform.environment[name]!,
      portableGhDir,
    ];
    const folders = ['GitHubCLI/bin', 'Programs/GitHub CLI', 'GitHub CLI', 'bin', '.'];
    for (final home in homes) {
      for (final folder in folders) {
        final candidate = _asExecutable(joinPath(home, folder));
        if (candidate != null) {
          return candidate;
        }
      }
    }
    return null;
  }

  static String? _asExecutable(String value) {
    final name = Platform.isWindows ? 'gh.exe' : 'gh';
    final type = FileSystemEntity.typeSync(value);
    if (type == FileSystemEntityType.directory) {
      final path = joinPath(value, name);
      return File(path).existsSync() ? path : null;
    }
    if (type == FileSystemEntityType.file) {
      return value;
    }
    return null;
  }
}
