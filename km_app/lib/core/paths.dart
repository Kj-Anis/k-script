/// Filesystem discovery for the shared token/quota files and the app settings.
library;

import 'dart:io';

/// Join a folder and a name with the platform separator.
String joinPath(String base, String name) {
  if (base.endsWith('/') || base.endsWith(r'\')) {
    return '$base$name';
  }
  return '$base${Platform.pathSeparator}$name';
}

class AppPaths {
  AppPaths._();

  /// `%APPDATA%\km_app` on Windows, `~/.km_app` elsewhere.
  static Directory get dataDir {
    final env = Platform.environment;
    final base = env['APPDATA'] ??
        env['XDG_CONFIG_HOME'] ??
        env['HOME'] ??
        Directory.current.path;
    final name = Platform.isWindows ? 'km_app' : '.km_app';
    return Directory(joinPath(base, name));
  }

  static File get settingsFile => File(joinPath(dataDir.path, 'settings.json'));

  static File get lastSessionLog =>
      File(joinPath(dataDir.path, 'last-session.log'));

  /// Where a `codespaces-tokens.json` / `codespaces-quota.json` may live.
  ///
  /// The app can be started from anywhere (a desktop shortcut, `flutter run`
  /// inside `km_app`, an installed build), so the current directory, the
  /// executable folder and its parents are all checked for the repository
  /// marker `cli/codespaces_cli.py`.
  static List<Directory> get searchRoots {
    final roots = <Directory>[];
    void add(Directory dir) {
      final path = dir.path;
      if (roots.any((item) => item.path.toLowerCase() == path.toLowerCase())) {
        return;
      }
      roots.add(dir);
    }

    add(Directory.current);

    var dir = Directory.current;
    for (var depth = 0; depth < 4; depth++) {
      final parent = dir.parent;
      if (parent.path == dir.path) {
        break;
      }
      dir = parent;
      add(dir);
    }

    var exe = File(Platform.resolvedExecutable).parent;
    add(exe);
    for (var depth = 0; depth < 8; depth++) {
      final parent = exe.parent;
      if (parent.path == exe.path) {
        break;
      }
      exe = parent;
      add(exe);
    }

    File markerFile(Directory dir) =>
        File(joinPath(joinPath(dir.path, 'cli'), 'codespaces_cli.py'));

    final marked = roots.where((dir) => markerFile(dir).existsSync()).toList();
    if (marked.isNotEmpty) {
      add(marked.first);
    }
    return roots;
  }

  /// The repository root, when one of the search roots contains `cli/`.
  static Directory? get repositoryRoot {
    for (final dir in searchRoots) {
      if (File(joinPath(joinPath(dir.path, 'cli'), 'codespaces_cli.py'))
          .existsSync()) {
        return dir;
      }
    }
    return null;
  }

  /// First `codespaces-tokens.json` in the search roots.
  static String? findTokenFile() {
    for (final dir in searchRoots) {
      final file = File(joinPath(dir.path, 'codespaces-tokens.json'));
      if (file.existsSync()) {
        return file.path;
      }
    }
    return null;
  }

  /// First folder with a quota file, then the repository root, then the
  /// user's app-data folder — a fresh PC has no repository files, but
  /// `%APPDATA%\km_app` is always writable.
  static String findStateDir() {
    for (final dir in searchRoots) {
      if (File(joinPath(dir.path, 'codespaces-quota.json')).existsSync() ||
          File(joinPath(dir.path, 'codespaces-quota.csv')).existsSync()) {
        return dir.path;
      }
    }
    final repo = repositoryRoot;
    if (repo != null) {
      return repo.path;
    }
    if (findTokenFile() != null) {
      return File(findTokenFile()!).parent.path;
    }
    return dataDir.path;
  }
}
