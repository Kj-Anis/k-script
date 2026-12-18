/// Bundled dependency discovery: the release build ships gh (and ssh) in a
/// `gh` folder next to the executable, and it must win over a system copy.
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:km_app/services/gh_locator.dart';

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('km-gh-locator');
  });

  tearDown(() async {
    if (await temp.exists()) {
      await temp.delete(recursive: true);
    }
  });

  String exeName() => Platform.isWindows ? 'gh.exe' : 'gh';

  test('finds the bundled gh inside the gh folder next to the exe', () {
    final ghDir = Directory('${temp.path}${Platform.pathSeparator}gh')
      ..createSync();
    final bundled = File(
      '${ghDir.path}${Platform.pathSeparator}${exeName()}',
    )..writeAsStringSync('');

    final found = GhLocator.locate(
      executablePath: '${temp.path}${Platform.pathSeparator}km_app.exe',
    );

    expect(found, bundled.path);
  });

  test('explicit path wins over the bundled copy', () {
    final ghDir = Directory('${temp.path}${Platform.pathSeparator}gh')
      ..createSync();
    File(
      '${ghDir.path}${Platform.pathSeparator}${exeName()}',
    ).writeAsStringSync('');
    final custom = File(
      '${temp.path}${Platform.pathSeparator}custom${Platform.isWindows ? '.exe' : ''}',
    )..writeAsStringSync('');

    final found = GhLocator.locate(
      explicit: custom.path,
      executablePath: '${temp.path}${Platform.pathSeparator}km_app.exe',
    );

    expect(found, custom.path);
  });

  test('falls back when nothing is bundled', () {
    File(
      '${temp.path}${Platform.pathSeparator}km_app.exe',
    ).writeAsStringSync('');
    // No gh folder here: whatever the machine has (or null) is acceptable;
    // the bundled path must simply not be returned.
    final found = GhLocator.locate(
      executablePath: '${temp.path}${Platform.pathSeparator}km_app.exe',
    );
    if (found != null) {
      expect(
        found.toLowerCase(),
        isNot(contains('${temp.path.toLowerCase()}${Platform.pathSeparator}gh')),
      );
    }
  });
}
