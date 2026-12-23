/// Scripted doubles for the pipeline tests: no network, no `gh`, no waiting.
library;

import 'dart:async';

import 'package:km_app/core/cancellation.dart';
import 'package:km_app/core/clock.dart';
import 'package:km_app/core/runtime.dart';
import 'package:km_app/core/sleeper.dart';
import 'package:km_app/models/codespace.dart';
import 'package:km_app/models/token_check.dart';
import 'package:km_app/services/codespace_api.dart';
import 'package:km_app/services/gh_runner.dart';
import 'package:km_app/services/web_probe.dart';

/// A clock the test moves forward; sleeping advances it.
class FakeClock extends Clock {
  FakeClock([DateTime? start])
      : _now = (start ?? DateTime.utc(2026, 12, 17, 9, 0, 0)).toUtc();

  DateTime _now;

  @override
  DateTime nowUtc() => _now;

  void advance(Duration duration) => _now = _now.add(duration);

  void set(DateTime value) => _now = value.toUtc();
}

/// Records every slice and moves [clock] forward instead of waiting.
class RecordingSleeper extends Sleeper {
  RecordingSleeper(this.clock);

  final FakeClock clock;
  final List<Duration> sleeps = <Duration>[];

  Duration get total =>
      sleeps.fold(Duration.zero, (sum, item) => sum + item);

  @override
  Future<void> sleep(Duration duration) async {
    sleeps.add(duration);
    clock.advance(duration);
  }
}

/// A [RunRuntime] wired to a fake clock, a recording sleeper and a log list.
RunRuntime fakeRuntime({
  FakeClock? clock,
  RecordingSleeper? sleeper,
  List<String>? log,
  CancellationToken? cancellation,
}) {
  final theClock = clock ?? FakeClock();
  return RunRuntime(
    clock: theClock,
    sleeper: sleeper ?? RecordingSleeper(theClock),
    cancellation: cancellation ?? CancellationToken(),
    log: (message) => log?.add(message),
  );
}

Codespace codespace({
  String name = 'cs1',
  String state = 'Available',
  String repo = 'o/r',
  int? idle = 30,
  String? webUrl,
}) {
  return Codespace({
    'name': name,
    'state': state,
    'repository': {'full_name': repo},
    'idle_timeout_minutes': idle,
    'web_url': ?webUrl,
  });
}

class FakeApi implements CodespaceApi {
  FakeApi({this.current});

  Codespace? current;
  final List<String> calls = <String>[];
  final List<({String token, String name})> stopCalls =
      <({String token, String name})>[];

  /// When greater than zero, the next stop request fails this many times.
  int stopFailures = 0;

  /// Per-token failures thrown from `findCodespace` (simulates a broken token).
  final Map<String, Object> findErrors = <String, Object>{};

  /// When set, the next start request fails with this error.
  Object? startError;

  /// When set, `createCodespace` fails with this error.
  Object? createError;

  String createdName = 'cs-created';
  bool createdStopped = false;

  void _setState(Codespace item, String state) {
    item.raw['state'] = state;
  }

  @override
  Future<TokenCheck> verify(String token) async => TokenCheck(
        ok: true,
        checkedAt: DateTime.utc(2026, 12, 17),
        login: 'someone',
        codespaces: '2',
      );

  @override
  Future<String> login(String token) async => 'someone';

  @override
  Future<List<Codespace>> listCodespaces(String token) async {
    calls.add('list');
    return [?current];
  }

  @override
  Future<Codespace> getCodespace(String token, String name) async {
    calls.add('get:$name');
    final item = current;
    if (item == null) {
      throw StateError('no codespace');
    }
    return item;
  }

  @override
  Future<Codespace?> findCodespace(
    String token, {
    String? name,
    String repo = '',
  }) async {
    calls.add('find');
    final failure = findErrors[token];
    if (failure != null) {
      throw failure;
    }
    return current;
  }

  @override
  Future<Codespace> createCodespace(
    String token, {
    required String repo,
    String? machine,
    int? idleTimeout,
    String? displayName,
  }) async {
    calls.add('create');
    final error = createError;
    if (error != null) {
      throw error;
    }
    final item = codespace(
      name: createdName,
      state: 'Available',
      repo: repo,
      idle: idleTimeout,
    );
    current = item;
    return item;
  }

  @override
  Future<void> startCodespace(String token, String name) async {
    calls.add('start');
    final error = startError;
    if (error != null) {
      throw error;
    }
    final item = current;
    if (item != null) {
      _setState(item, 'Available');
    }
  }

  @override
  Future<void> stopCodespace(String token, String name) async {
    calls.add('stop');
    stopCalls.add((token: token, name: name));
    if (stopFailures > 0) {
      stopFailures -= 1;
      throw StateError('stop failed');
    }
    final item = current;
    if (item != null) {
      _setState(item, 'Shutdown');
    }
  }

  @override
  Future<void> setIdleTimeout(String token, String name, int minutes) async {
    calls.add('idle:$minutes');
    final item = current;
    if (item != null) {
      item.setIdleTimeout(minutes);
    }
  }

  @override
  Future<DateTime?> serverTime() async => DateTime.utc(2026, 12, 17, 9, 0, 0);
}

class FakeGh implements GhRunner {
  FakeGh({this.portsJson = '[]'});

  final List<String> scripts = <String>[];
  final List<List<String>> commands = <List<String>>[];
  String portsJson;

  /// Optional override; return null for the built-in behaviour.
  Future<GhResult?> Function(String script)? responder;

  @override
  String? get executable => 'gh';

  @override
  Future<GhResult> run(
    String token,
    List<String> args, {
    Duration timeout = const Duration(seconds: 120),
    bool check = false,
  }) async {
    commands.add(args);
    if (args.contains('ports') && args.contains('--json')) {
      return GhResult(0, portsJson, '');
    }
    return const GhResult(0, '', '');
  }

  @override
  Future<GhResult> ssh(
    String token,
    String name,
    String script, {
    Duration timeout = const Duration(seconds: 300),
    bool check = false,
  }) async {
    scripts.add(script);
    final custom = await responder?.call(script);
    if (custom != null) {
      return custom;
    }
    if (script.contains('echo ready')) {
      return const GhResult(0, 'ready', '');
    }
    if (script.contains('docker info')) {
      return const GhResult(0, '24.0.7', '');
    }
    if (script.contains('docker inspect')) {
      return const GhResult(0, 'true', '');
    }
    if (script.contains('clone') && script.contains('echo clone-ok')) {
      return const GhResult(0, 'clone-ok', '');
    }
    if (script.contains('tail -n 15')) {
      return const GhResult(0, 'deploy starting\n---\nminer-ok', '');
    }
    if (script.contains('pgrep')) {
      return const GhResult(0, 'miner-ok', '');
    }
    return const GhResult(0, '', '');
  }

  int count(String needle) =>
      scripts.where((script) => script.contains(needle)).length;
}

class FakeProbe implements WebProbe {
  FakeProbe({this.code = 200});

  int? code;
  final List<String> urls = <String>[];

  @override
  Future<int?> status(
    String url, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    urls.add(url);
    return code;
  }
}
