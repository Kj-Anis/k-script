/// `gh` process calls: ssh, ports and the command that forwards them.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../core/cancellation.dart';
import '../core/constants.dart';
import '../core/errors.dart';
import '../core/paths.dart';

class GhResult {
  const GhResult(this.code, this.stdout, this.stderr);

  final int code;
  final String stdout;
  final String stderr;

  bool get ok => code == 0;

  /// stdout when there is any, otherwise stderr, trimmed.
  String get message {
    final out = stdout.trim();
    if (out.isNotEmpty) {
      return out;
    }
    return stderr.trim();
  }

  /// The first [limit] characters of [message], for an error box.
  String messageUpTo(int limit) {
    final text = message;
    return text.length <= limit ? text : '${text.substring(0, limit)}…';
  }
}

abstract class GhRunner {
  String? get executable;

  Future<GhResult> run(
    String token,
    List<String> args, {
    Duration timeout = const Duration(seconds: 120),
    bool check = false,
  });

  Future<GhResult> ssh(
    String token,
    String name,
    String script, {
    Duration timeout = const Duration(seconds: 300),
    bool check = false,
  });
}

class SystemGhRunner implements GhRunner {
  SystemGhRunner({
    required this.cancellation,
    this.executable,
  });

  @override
  final String? executable;

  final CancellationToken cancellation;

  void _prepareChildEnvironment(Map<String, String> env) {
    // gh codespace ssh scans ~/.ssh and errors out on a fresh user profile
    // (Windows Server images have no .ssh folder yet). Create it before the
    // child runs; HOME is also pointed at the profile in case it is missing.
    final profile = (env['USERPROFILE'] ?? env['HOME'] ?? '').trim();
    if (profile.isEmpty) {
      return;
    }
    if ((env['HOME'] ?? '').trim().isEmpty) {
      env['HOME'] = profile;
    }
    try {
      Directory(joinPath(profile, '.ssh')).createSync(recursive: true);
    } on Object {
      // Not fatal here; gh will report its own error.
    }
  }

  Map<String, String> _environment(String token) {
    final env = Map<String, String>.from(Platform.environment);
    env['GH_TOKEN'] = token;
    env.remove('GITHUB_TOKEN');
    env['GH_NO_UPDATE_NOTIFIER'] = '1';
    env['GH_PROMPT_DISABLED'] = '1';
    _prepareChildEnvironment(env);
    final exe = executable;
    if (exe != null && exe.trim().isNotEmpty) {
      // `gh codespace ssh` hands the session to OpenSSH's `ssh`. The bundled
      // ssh lives beside a bundled gh, so that folder goes first on PATH for
      // the child process; an installed gh keeps the system ssh.
      final dir = File(exe).parent.path;
      String? pathKey;
      for (final key in env.keys) {
        if (key.toLowerCase() == 'path') {
          pathKey = key;
          break;
        }
      }
      final separator = Platform.isWindows ? ';' : ':';
      if (pathKey == null) {
        env['PATH'] = dir;
      } else {
        final existing = env[pathKey] ?? '';
        env[pathKey] = existing.isEmpty ? dir : '$dir$separator$existing';
      }
    }
    // Go's GitHub CLI honors SSL_CERT_FILE: use the bundled public CA chain
    // next to the exe so a trimmed Windows root store can still reach GitHub.
    final certs = File(
      joinPath(joinPath(File(Platform.resolvedExecutable).parent.path, 'certs'), 'bundled-ca.pem'),
    );
    if (certs.existsSync()) {
      env['SSL_CERT_FILE'] = certs.path;
    }
    return env;
  }

  @override
  Future<GhResult> run(
    String token,
    List<String> args, {
    Duration timeout = const Duration(seconds: 120),
    bool check = false,
  }) async {
    final exe = executable;
    if (exe == null || exe.isEmpty) {
      throw const PipelineException(ghMissingMessage);
    }
    cancellation.throwIfCancelled();

    final Process process;
    try {
      process = await Process.start(
        exe,
        args,
        environment: _environment(token),
        runInShell: false,
      );
    } on ProcessException catch (error) {
      throw PipelineException('could not run "$exe": ${error.message}');
    }

    final stdoutFuture = process.stdout.transform(utf8.decoder).join();
    final stderrFuture = process.stderr.transform(utf8.decoder).join();
    unawaited(process.stdin.close());

    int code;
    try {
      code = await process.exitCode.timeout(timeout);
    } on TimeoutException {
      process.kill();
      return GhResult(124, '', 'gh timed out after ${timeout.inSeconds}s');
    }
    final stdoutText = await stdoutFuture;
    final stderrText = await stderrFuture;
    final result = GhResult(code, stdoutText, stderrText);
    if (check && code != 0) {
      final what = args.take(3).join(' ');
      throw PipelineException('gh $what failed: ${result.messageUpTo(400)}');
    }
    return result;
  }

  @override
  Future<GhResult> ssh(
    String token,
    String name,
    String script, {
    Duration timeout = const Duration(seconds: 300),
    bool check = false,
  }) async {
    // gh joins the trailing arguments with spaces before handing them to ssh,
    // so the whole script must be one argument.
    final result = await run(
      token,
      ['codespace', 'ssh', '-c', name, '--', script],
      timeout: timeout,
    );
    // gh/ssh noise that is not a command failure.
    final cleaned = result.stderr
        .split('\n')
        .where((line) =>
            !line.contains('post-quantum') &&
            !line.contains('store now, decrypt later') &&
            !line.contains('openssh.com/pq.html'))
        .join('\n')
        .trim();
    final trimmed = GhResult(result.code, result.stdout.trim(), cleaned);
    if (check && result.code != 0) {
      throw PipelineException('remote command failed (rc=${result.code}): '
          '${trimmed.messageUpTo(600)}');
    }
    return trimmed;
  }
}
