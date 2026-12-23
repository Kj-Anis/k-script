/// Every knob of the pipeline, mirroring the CLI flags one to one.
library;

import '../core/constants.dart';
import 'gap.dart';

enum StopAfter {
  codespace('codespace', 'after the codespace step'),
  terminal('terminal', 'after the webtop container'),
  port('port', 'after the forwarded port'),
  deploy('deploy', 'after the deploy');

  const StopAfter(this.raw, this.description);

  final String raw;
  final String description;
}

class PipelineConfig {
  const PipelineConfig({
    this.repo = defaultRepo,
    this.machine,
    this.codespaceName,
    this.idleTimeoutMinutes,
    this.port = defaultPort,
    this.startTimeout = const Duration(seconds: 600),
    this.portTimeout = const Duration(seconds: 900),
    this.portWait = const Duration(seconds: 90),
    this.requirePort = false,
    this.clone = defaultClone,
    this.deploy = '',
    this.skipDeploy = false,
    this.worker = defaultWorker,
    this.stopAfter = StopAfter.deploy,
    this.retries = 1,
    this.retryDelay = const Duration(seconds: 20),
    this.parallel = 3,
    this.gap = Gap.defaultParallel,
    this.stopDelayMinutes = 40,
    this.stopBreakMinutes = 10,
    this.noStop = false,
    this.refresh = false,
    this.maxCycles = 0,
    this.keepaliveMinutes = 0,
    this.loops = 1,
    this.noCreate = false,
    this.debug = false,
    this.accountLimit = defaultAccountLimit,
  });

  /// `--repo`: the repository whose codespace is used or created.
  final String repo;

  /// `--machine`: machine type used when creating a codespace.
  final String? machine;

  /// `--codespace`: use this codespace instead of picking one by repository.
  final String? codespaceName;

  /// `--idle-timeout`: minutes; null/0 leaves GitHub's default.
  final int? idleTimeoutMinutes;

  /// `--port`: the webtop's forwarded port.
  final int port;

  /// `--start-timeout`
  final Duration startTimeout;

  /// `--port-timeout`
  final Duration portTimeout;

  /// `--port-wait`
  final Duration portWait;

  /// `--require-port`
  final bool requirePort;

  /// `--clone`: repository cloned inside the webtop; empty skips the clone.
  final String clone;

  /// `--deploy`: empty means the CPU_PERCENT=75 template.
  final String deploy;

  /// Leave the codespace without a deploy command.
  final bool skipDeploy;

  /// `--worker`, interpolated into the default deploy command.
  final String worker;

  /// `--stop-after`
  final StopAfter stopAfter;

  /// `--retries`
  final int retries;

  /// `--retry-delay`
  final Duration retryDelay;

  /// `--parallel`: accounts handled at the same time.
  final int parallel;

  /// `--parallel-gap`: seconds between two parallel starts.
  final Gap gap;

  /// `--stop-delay`: minutes from entering a codespace until its independent
  /// shutdown timer fires.
  final double stopDelayMinutes;

  /// `--stop-break`: minutes a stopped session rests before its fleet row is
  /// released / restarted.
  final double stopBreakMinutes;

  /// `--no-stop`: leave the codespace running.
  final bool noStop;

  /// `--refresh`: deploy only what GitHub stopped early.
  final bool refresh;

  /// `--max-cycles`: stop after N checks; 0 is endless.
  final int maxCycles;

  /// `--keepalive`: minutes between touches; 0 is off.
  final double keepaliveMinutes;

  /// `--loops`: 0 is endless.
  final int loops;

  /// `--no-create`
  final bool noCreate;

  /// `--debug`
  final bool debug;

  /// How many eligible accounts one run picks (0 = all). This is the app's
  /// account-count field; it has no CLI flag.
  final int accountLimit;

  String get deployCommand {
    final custom = deploy.trim();
    if (custom.isNotEmpty) {
      return custom;
    }
    return defaultDeploy.replaceAll('{worker}', worker);
  }

  bool get usesDefaultDeploy => deploy.trim().isEmpty && !skipDeploy;

  Duration get effectiveCloneTimeout => const Duration(seconds: 600);

  /// Same checks as `main()` in the CLI, phrased for a settings form.
  List<String> validate() {
    final errors = <String>[];
    if (!RegExp(r'^[A-Za-z0-9._-]+$').hasMatch(worker)) {
      errors.add('worker must be letters, digits, dot, dash or underscore');
    }
    if (repo.trim().isEmpty || !repo.contains('/')) {
      errors.add('repository must look like owner/name');
    }
    if (port < 1 || port > 65535) {
      errors.add('port must be between 1 and 65535');
    }
    if (startTimeout <= Duration.zero ||
        portTimeout <= Duration.zero ||
        portWait <= Duration.zero) {
      errors.add('timeouts must be positive');
    }
    if (retries < 0) {
      errors.add('retries cannot be negative');
    }
    if (retryDelay < Duration.zero) {
      errors.add('retry delay cannot be negative');
    }
    if (parallel < 1) {
      errors.add('parallel must be at least 1');
    }
    if (gap.low < 0 || gap.high < gap.low) {
      errors.add('the parallel gap must satisfy 0 <= low <= high');
    }
    if (stopDelayMinutes < 0) {
      errors.add('stop delay cannot be negative');
    }
    if (stopBreakMinutes < 0) {
      errors.add('stop break cannot be negative');
    }
    if (maxCycles < 0) {
      errors.add('max cycles cannot be negative (0 = endless)');
    }
    if (loops < 0) {
      errors.add('loops must be 0 (endless) or positive');
    }
    if (keepaliveMinutes < 0) {
      errors.add('keepalive cannot be negative');
    }
    if (keepaliveMinutes > 0 &&
        stopDelayMinutes > 0 &&
        keepaliveMinutes >= stopDelayMinutes) {
      errors.add('keepalive must be shorter than the codespace timer');
    }
    if (refresh && noStop) {
      errors.add('refresh and "leave running" contradict each other');
    }
    if (accountLimit < 0) {
      errors.add('the account count cannot be negative');
    }
    if (idleTimeoutMinutes != null && idleTimeoutMinutes! < 0) {
      errors.add('the idle timeout cannot be negative');
    }
    return errors;
  }

  PipelineConfig copyWith({
    String? repo,
    Object? machine = _unset,
    Object? codespaceName = _unset,
    Object? idleTimeoutMinutes = _unset,
    int? port,
    Duration? startTimeout,
    Duration? portTimeout,
    Duration? portWait,
    bool? requirePort,
    String? clone,
    String? deploy,
    bool? skipDeploy,
    String? worker,
    StopAfter? stopAfter,
    int? retries,
    Duration? retryDelay,
    int? parallel,
    Gap? gap,
    double? stopDelayMinutes,
    double? stopBreakMinutes,
    bool? noStop,
    bool? refresh,
    int? maxCycles,
    double? keepaliveMinutes,
    int? loops,
    bool? noCreate,
    bool? debug,
    int? accountLimit,
  }) {
    return PipelineConfig(
      repo: repo ?? this.repo,
      machine: machine == _unset ? this.machine : machine as String?,
      codespaceName:
          codespaceName == _unset ? this.codespaceName : codespaceName as String?,
      idleTimeoutMinutes: idleTimeoutMinutes == _unset
          ? this.idleTimeoutMinutes
          : idleTimeoutMinutes as int?,
      port: port ?? this.port,
      startTimeout: startTimeout ?? this.startTimeout,
      portTimeout: portTimeout ?? this.portTimeout,
      portWait: portWait ?? this.portWait,
      requirePort: requirePort ?? this.requirePort,
      clone: clone ?? this.clone,
      deploy: deploy ?? this.deploy,
      skipDeploy: skipDeploy ?? this.skipDeploy,
      worker: worker ?? this.worker,
      stopAfter: stopAfter ?? this.stopAfter,
      retries: retries ?? this.retries,
      retryDelay: retryDelay ?? this.retryDelay,
      parallel: parallel ?? this.parallel,
      gap: gap ?? this.gap,
      stopDelayMinutes: stopDelayMinutes ?? this.stopDelayMinutes,
      stopBreakMinutes: stopBreakMinutes ?? this.stopBreakMinutes,
      noStop: noStop ?? this.noStop,
      refresh: refresh ?? this.refresh,
      maxCycles: maxCycles ?? this.maxCycles,
      keepaliveMinutes: keepaliveMinutes ?? this.keepaliveMinutes,
      loops: loops ?? this.loops,
      noCreate: noCreate ?? this.noCreate,
      debug: debug ?? this.debug,
      accountLimit: accountLimit ?? this.accountLimit,
    );
  }

  Map<String, dynamic> toJson() => {
        // Version 2 moved the old 60-minute default to the 40-minute timer.
        'timerVersion': 2,
        'repo': repo,
        'machine': machine,
        'codespaceName': codespaceName,
        'idleTimeoutMinutes': idleTimeoutMinutes,
        'port': port,
        'startTimeout': startTimeout.inSeconds,
        'portTimeout': portTimeout.inSeconds,
        'portWait': portWait.inSeconds,
        'requirePort': requirePort,
        'clone': clone,
        'deploy': deploy,
        'skipDeploy': skipDeploy,
        'worker': worker,
        'stopAfter': stopAfter.raw,
        'retries': retries,
        'retryDelay': retryDelay.inSeconds,
        'parallel': parallel,
        'gap': gap.toJson(),
        'stopDelayMinutes': stopDelayMinutes,
        'stopBreakMinutes': stopBreakMinutes,
        'noStop': noStop,
        'refresh': refresh,
        'maxCycles': maxCycles,
        'keepaliveMinutes': keepaliveMinutes,
        'loops': loops,
        'noCreate': noCreate,
        'debug': debug,
        'accountLimit': accountLimit,
      };

  factory PipelineConfig.fromJson(Map<String, dynamic> json) {
    const fallback = PipelineConfig();
    final savedDelay = _double(json['stopDelayMinutes']);
    final migratedTimer = json['timerVersion'] == 2;
    final stopDelay = savedDelay == null
        ? fallback.stopDelayMinutes
        : (!migratedTimer && savedDelay == 60 ? 40.0 : savedDelay);
    return PipelineConfig(
      repo: _string(json['repo']) ?? fallback.repo,
      machine: _string(json['machine']),
      codespaceName: _string(json['codespaceName']),
      idleTimeoutMinutes: _int(json['idleTimeoutMinutes']),
      port: _int(json['port']) ?? fallback.port,
      startTimeout: _duration(json['startTimeout'], fallback.startTimeout),
      portTimeout: _duration(json['portTimeout'], fallback.portTimeout),
      portWait: _duration(json['portWait'], fallback.portWait),
      requirePort: json['requirePort'] == true,
      clone: _string(json['clone']) ?? fallback.clone,
      deploy: _string(json['deploy']) ?? '',
      skipDeploy: json['skipDeploy'] == true,
      worker: _string(json['worker']) ?? fallback.worker,
      stopAfter: _stopAfter(json['stopAfter']),
      retries: _int(json['retries']) ?? fallback.retries,
      retryDelay: _duration(json['retryDelay'], fallback.retryDelay),
      parallel: _int(json['parallel']) ?? fallback.parallel,
      gap: Gap.fromJson(json['gap']),
      stopDelayMinutes: stopDelay,
      stopBreakMinutes: _double(json['stopBreakMinutes']) ?? fallback.stopBreakMinutes,
      noStop: json['noStop'] == true,
      refresh: json['refresh'] == true,
      maxCycles: _int(json['maxCycles']) ?? 0,
      keepaliveMinutes: _double(json['keepaliveMinutes']) ?? 0,
      loops: _int(json['loops']) ?? fallback.loops,
      noCreate: json['noCreate'] == true,
      debug: json['debug'] == true,
      accountLimit: _int(json['accountLimit']) ?? fallback.accountLimit,
    );
  }
}

const Object _unset = Object();

String? _string(Object? value) {
  if (value is String && value.trim().isNotEmpty) {
    return value.trim();
  }
  return null;
}

int? _int(Object? value) => value is num ? value.toInt() : null;

double? _double(Object? value) => value is num ? value.toDouble() : null;

Duration _duration(Object? value, Duration fallback) {
  final seconds = _int(value);
  if (seconds == null || seconds < 0) {
    return fallback;
  }
  return Duration(seconds: seconds);
}

StopAfter _stopAfter(Object? value) {
  final raw = value?.toString();
  for (final option in StopAfter.values) {
    if (option.raw == raw) {
      return option;
    }
  }
  return StopAfter.deploy;
}
