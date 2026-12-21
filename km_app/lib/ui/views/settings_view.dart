/// Settings: paths, TLS, and every pipeline knob the CLI has.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../controllers/app_controller.dart';
import '../../core/format.dart';
import '../../models/app_settings.dart';
import '../../models/gap.dart';
import '../../models/pipeline_config.dart';
import '../app_scope.dart';
import '../dialogs/appwrite_dialog.dart';
import '../dialogs/turso_dialog.dart';
import '../widgets/panel.dart';
import '../widgets/status_chip.dart';

class SettingsView extends StatefulWidget {
  const SettingsView({super.key});

  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView> {
  late AppSettings _initial;
  late final Map<String, TextEditingController> _fields = {};
  late AppThemeMode _theme;
  late AccountSourceKind _source;
  late StopAfter _stopAfter;
  bool _insecure = false;
  bool _requirePort = false;
  bool _noCreate = false;
  bool _skipDeploy = false;
  bool _debug = false;
  bool _noStop = false;
  bool _refresh = false;
  bool _live = false;
  String? _error;
  bool _saving = false;

  static const _keys = [
    'tokenFile',
    'stateDir',
    'ghPath',
    'caBundle',
    'machineName',
    'fleetStaleHours',
    'fleetEmail',
    'fleetPassword',
    'repo',
    'codespaceName',
    'machine',
    'idleTimeout',
    'port',
    'clone',
    'deploy',
    'worker',
    'startTimeout',
    'portTimeout',
    'portWait',
    'retries',
    'retryDelay',
    'parallel',
    'gap',
    'stopDelay',
    'stopBreak',
    'maxCycles',
    'keepalive',
    'loops',
  ];

  @override
  void initState() {
    super.initState();
    _initial = AppScope.read(context).settings;
    final config = _initial.config;
    _theme = _initial.theme;
    _source = _initial.source;
    _stopAfter = config.stopAfter;
    _insecure = _initial.insecure;
    _requirePort = config.requirePort;
    _noCreate = config.noCreate;
    _skipDeploy = config.skipDeploy;
    _debug = config.debug;
    _noStop = config.noStop;
    _refresh = config.refresh;
    _live = _initial.liveUpdates;

    final values = <String, String>{
      'tokenFile': _initial.tokenFile ?? '',
      'stateDir': _initial.stateDir ?? '',
      'ghPath': _initial.ghPath ?? '',
      'caBundle': _initial.caBundle ?? '',
      'machineName': _initial.machineName,
      'fleetStaleHours': '${_initial.fleetStaleHours}',
      'fleetEmail': _initial.fleetEmail,
      'fleetPassword': _initial.fleetPassword,
      'repo': config.repo,
      'codespaceName': config.codespaceName ?? '',
      'machine': config.machine ?? '',
      'idleTimeout': config.idleTimeoutMinutes?.toString() ?? '',
      'port': '${config.port}',
      'clone': config.clone,
      'deploy': config.deploy,
      'worker': config.worker,
      'startTimeout': '${config.startTimeout.inSeconds}',
      'portTimeout': '${config.portTimeout.inSeconds}',
      'portWait': '${config.portWait.inSeconds}',
      'retries': '${config.retries}',
      'retryDelay': '${config.retryDelay.inSeconds}',
      'parallel': '${config.parallel}',
      'gap': config.gap.toJson(),
      'stopDelay': number(config.stopDelayMinutes),
      'stopBreak': number(config.stopBreakMinutes),
      'maxCycles': '${config.maxCycles}',
      'keepalive': number(config.keepaliveMinutes),
      'loops': '${config.loops}',
    };
    for (final key in _keys) {
      _fields[key] = TextEditingController(text: values[key]);
    }
  }

  @override
  void dispose() {
    for (final controller in _fields.values) {
      controller.dispose();
    }
    super.dispose();
  }

  String _text(String key) => _fields[key]!.text.trim();

  int _int(String key, int fallback) => int.tryParse(_text(key)) ?? fallback;

  double _double(String key, double fallback) =>
      double.tryParse(_text(key).replaceAll(',', '.')) ?? fallback;

  Gap _gap(Gap fallback) {
    final raw = _text('gap');
    if (raw.isEmpty) {
      return fallback;
    }
    try {
      return Gap.parse(raw);
    } on FormatException {
      return fallback;
    }
  }

  PipelineConfig _config() {
    final base = _initial.config;
    return base.copyWith(
      repo: _text('repo'),
      codespaceName: _text('codespaceName').isEmpty
          ? null
          : _text('codespaceName'),
      machine: _text('machine').isEmpty ? null : _text('machine'),
      idleTimeoutMinutes: _text('idleTimeout').isEmpty
          ? null
          : _int('idleTimeout', 0),
      port: _int('port', base.port),
      startTimeout: Duration(seconds: _int('startTimeout', 600)),
      portTimeout: Duration(seconds: _int('portTimeout', 900)),
      portWait: Duration(seconds: _int('portWait', 90)),
      requirePort: _requirePort,
      clone: _text('clone'),
      deploy: _text('deploy'),
      skipDeploy: _skipDeploy,
      worker: _text('worker'),
      stopAfter: _stopAfter,
      retries: _int('retries', 1),
      retryDelay: Duration(seconds: _int('retryDelay', 20)),
      parallel: _int('parallel', 3),
      gap: _gap(base.gap),
      stopDelayMinutes: _double('stopDelay', 60),
      stopBreakMinutes: _double('stopBreak', 10),
      noStop: _noStop,
      refresh: _refresh,
      maxCycles: _int('maxCycles', 0),
      keepaliveMinutes: _double('keepalive', 0),
      loops: _int('loops', 1),
      noCreate: _noCreate,
      debug: _debug,
    );
  }

  Future<void> _save(AppController app) async {
    final config = _config();
    final problems = config.validate();
    if (problems.isNotEmpty) {
      setState(() => _error = problems.first);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    await app.applySettings(
      _initial.copyWith(
        tokenFile: _text('tokenFile').isEmpty ? null : _text('tokenFile'),
        stateDir: _text('stateDir').isEmpty ? null : _text('stateDir'),
        ghPath: _text('ghPath').isEmpty ? null : _text('ghPath'),
        caBundle: _text('caBundle').isEmpty ? null : _text('caBundle'),
        insecure: _insecure,
        theme: _theme,
        source: _source,
        machineName: _text('machineName'),
        fleetStaleHours: _int('fleetStaleHours', 4).clamp(1, 72),
        liveUpdates: _live,
        fleetEmail: _text('fleetEmail'),
        fleetPassword: _text('fleetPassword'),
        config: config,
      ),
    );
    if (!mounted) {
      return;
    }
    setState(() => _saving = false);
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Settings saved.')));
  }

  Future<void> _reset(AppController app) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Restore the default pipeline settings?'),
        content: const Text(
          'Paths, the theme and the fleet connections are kept. Every '
          'pipeline and round value goes back to the CLI defaults.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Restore'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    await app.applySettings(_initial.copyWith(config: const PipelineConfig()));
    if (!mounted) {
      return;
    }
    setState(() {
      _initial = app.settings;
    });
    // Recreate the controllers from the restored values.
    final config = app.settings.config;
    _fields['machineName']!.text = app.settings.machineName;
    _fields['fleetStaleHours']!.text = '${app.settings.fleetStaleHours}';
    _fields['fleetEmail']!.text = app.settings.fleetEmail;
    _fields['fleetPassword']!.text = app.settings.fleetPassword;
    _fields['repo']!.text = config.repo;
    _fields['codespaceName']!.text = config.codespaceName ?? '';
    _fields['machine']!.text = config.machine ?? '';
    _fields['idleTimeout']!.text = config.idleTimeoutMinutes?.toString() ?? '';
    _fields['port']!.text = '${config.port}';
    _fields['clone']!.text = config.clone;
    _fields['deploy']!.text = config.deploy;
    _fields['worker']!.text = config.worker;
    _fields['startTimeout']!.text = '${config.startTimeout.inSeconds}';
    _fields['portTimeout']!.text = '${config.portTimeout.inSeconds}';
    _fields['portWait']!.text = '${config.portWait.inSeconds}';
    _fields['retries']!.text = '${config.retries}';
    _fields['retryDelay']!.text = '${config.retryDelay.inSeconds}';
    _fields['parallel']!.text = '${config.parallel}';
    _fields['gap']!.text = config.gap.toJson();
    _fields['stopDelay']!.text = number(config.stopDelayMinutes);
    _fields['stopBreak']!.text = number(config.stopBreakMinutes);
    _fields['maxCycles']!.text = '${config.maxCycles}';
    _fields['keepalive']!.text = number(config.keepaliveMinutes);
    _fields['loops']!.text = '${config.loops}';
    setState(() {
      _stopAfter = config.stopAfter;
      _requirePort = config.requirePort;
      _noCreate = config.noCreate;
      _skipDeploy = config.skipDeploy;
      _debug = config.debug;
      _noStop = config.noStop;
      _refresh = config.refresh;
      _live = app.settings.liveUpdates;
    });
  }

  Future<void> _checkTls(AppController app) async {
    final result = await app.probeTls();
    if (!mounted) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (context) {
        final scheme = Theme.of(context).colorScheme;
        return AlertDialog(
          title: Text(result.ok ? 'TLS works' : 'TLS failed'),
          content: SizedBox(
            width: 520,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  result.ok
                      ? 'The handshake succeeded using: ${result.source}'
                      : 'No trust source worked: ${result.error}',
                  style: TextStyle(
                    color: result.ok ? const Color(0xFF19B98A) : scheme.error,
                    height: 1.4,
                  ),
                ),
                if (result.attempts.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  Text(
                    'Attempts',
                    style: Theme.of(context).textTheme.labelLarge,
                  ),
                  const SizedBox(height: 6),
                  for (final line in result.attempts)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 3),
                      child: Text(
                        line,
                        style: const TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 12,
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
          actions: [
            FilledButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Close'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final scheme = Theme.of(context).colorScheme;

    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Panel(
                  title: 'App',
            subtitle: 'Theme and where the app looks for its files.',
            trailing: StatusChip(
              label: app.initialized ? 'ready' : 'loading',
              tone: StatusTone.info,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _row([
                  _dropdown<AppThemeMode>(
                    label: 'Theme',
                    value: _theme,
                    values: AppThemeMode.values,
                    labelOf: (mode) => mode.label,
                    onChanged: (value) => setState(() => _theme = value),
                  ),
                  _dropdown<AccountSourceKind>(
                    label: 'Account source',
                    value: _source,
                    values: AccountSourceKind.values,
                    labelOf: (kind) => kind.label,
                    onChanged: (value) => setState(() => _source = value),
                  ),
                ]),
                const SizedBox(height: 12),
                _row([
                  _field(
                    'tokenFile',
                    'Token file',
                    hint: app.tokenStore.file.path,
                    helper: 'Empty means: discover it next to the app',
                  ),
                  _field(
                    'stateDir',
                    'State folder',
                    hint: app.resolvedStateDir,
                    helper: 'Holds the quota journal and the log',
                  ),
                ]),
                const SizedBox(height: 12),
                _row([
                  _field(
                    'ghPath',
                    'gh executable',
                    hint: app.resolvedGhPath ?? 'not found',
                    helper: 'Needed for ssh and forwarded ports',
                  ),
                  _field(
                    'caBundle',
                    'CA bundle (PEM)',
                    hint: 'empty: Windows store',
                    helper: 'Only for a trimmed root store',
                  ),
                ]),
                const SizedBox(height: 10),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _insecure,
                  onChanged: (value) => setState(() => _insecure = value),
                  title: const Text('Skip TLS verification'),
                  subtitle: const Text(
                    'Last resort, exactly like --insecure: the tokens travel '
                    'unverified.',
                  ),
                ),
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: () => _checkTls(app),
                    icon: const Icon(Icons.verified_user_outlined, size: 18),
                    label: const Text('Check TLS'),
                  ),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () async {
                        await showDialog<void>(
                          context: context,
                          builder: (context) => const AppwriteDialog(),
                        );
                        if (mounted) {
                          setState(() => _initial = app.settings);
                        }
                      },
                      icon: const Icon(Icons.cloud_outlined, size: 18),
                      label: const Text('Appwrite connection'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () async {
                        await showDialog<void>(
                          context: context,
                          builder: (context) => const TursoDialog(),
                        );
                        if (mounted) {
                          setState(() => _initial = app.settings);
                        }
                      },
                      icon: const Icon(Icons.storage_rounded, size: 18),
                      label: const Text('Turso connection'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Panel(
            title: 'Fleet identity',
            subtitle:
                'Every PC that runs KM needs its own name. It is written into '
                'claimedBy, so the other PCs can see which account is busy and '
                'take over a claim only when it goes stale.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _row([
                  _field(
                    'machineName',
                    'This PC',
                    hint: app.machineName,
                    helper: 'Empty: the Windows computer name',
                  ),
                  _field(
                    'fleetStaleHours',
                    'Stale claim (hours)',
                    digits: true,
                    hint: '4',
                    helper: 'A claim older than this may be taken over',
                  ),
                ]),
                const SizedBox(height: 10),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _live,
                  onChanged: (value) => setState(() => _live = value),
                  title: const Text('Live updates'),
                  subtitle: const Text(
                    'Appwrite: watch the shared table over a WebSocket using '
                    'the read-only fleet account below. Turso: poll the table '
                    'every 15 seconds (no Appwrite login is used).',
                  ),
                ),
                const SizedBox(height: 8),
                _row([
                  _field(
                    'fleetEmail',
                    'Fleet account e-mail',
                    hint: 'km-fleet@example.com',
                    helper: 'The Appwrite user that may read the table',
                  ),
                  _field(
                    'fleetPassword',
                    'Fleet account password',
                    helper: 'Stored in settings.json, like the API key',
                    obscure: true,
                  ),
                ]),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Panel(
            title: 'Pipeline',
            subtitle:
                'The codespace, the webtop container and the deploy '
                'command. Empty values fall back to the CLI defaults.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _row([
                  _field('repo', 'Repository', hint: 'owner/name'),
                  _field(
                    'codespaceName',
                    'Codespace name',
                    hint: 'empty: pick by repository',
                  ),
                  _field('machine', 'Machine', hint: 'empty: GitHub default'),
                ]),
                const SizedBox(height: 12),
                _row([
                  _field(
                    'idleTimeout',
                    'Idle timeout (min)',
                    digits: true,
                    hint: 'empty: default',
                  ),
                  _field('port', 'Webtop port', digits: true),
                  _field('startTimeout', 'Start timeout (s)', digits: true),
                  _field('portTimeout', 'Port timeout (s)', digits: true),
                  _field('portWait', 'Port wait (s)', digits: true),
                ]),
                const SizedBox(height: 12),
                _row([
                  _field('clone', 'Clone repository', hint: 'empty: no clone'),
                  _field('worker', 'Worker'),
                ]),
                const SizedBox(height: 12),
                TextField(
                  controller: _fields['deploy'],
                  minLines: 1,
                  maxLines: 3,
                  style: const TextStyle(fontFamily: 'Consolas', fontSize: 13),
                  decoration: const InputDecoration(
                    labelText: 'Deploy command',
                    hintText: 'empty: the CPU_PERCENT=75 default',
                    helperText:
                        'Runs inside the webtop after the clone; {worker} is '
                        'replaced with the worker name in the default command.',
                  ),
                ),
                const SizedBox(height: 8),
                _dropdown<StopAfter>(
                  label: 'Stop after',
                  value: _stopAfter,
                  values: StopAfter.values,
                  labelOf: (option) => option.description,
                  onChanged: (value) => setState(() => _stopAfter = value),
                ),
                const SizedBox(height: 4),
                _switches([
                  (
                    'Require the forwarded port',
                    _requirePort,
                    (v) => _requirePort = v,
                  ),
                  ('Never create a codespace', _noCreate, (v) => _noCreate = v),
                  ('Skip the deploy', _skipDeploy, (v) => _skipDeploy = v),
                  ('Debug logging', _debug, (v) => _debug = v),
                ]),
              ],
            ),
          ),
          const SizedBox(height: 18),
          Panel(
            title: 'Retries, parallelism and the session hour',
            subtitle:
                'The round stops a session after the hour, rests, and '
                'starts it again as a fresh session. Parallelism is capped at '
                '3, with 30-60 s between starts.',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _row([
                  _field('parallel', 'Parallel accounts', digits: true),
                  _field('gap', 'Start gap (s or min-max)', hint: '30-60'),
                  _field('retries', 'Retries', digits: true),
                  _field('retryDelay', 'Retry delay (s)', digits: true),
                ]),
                const SizedBox(height: 12),
                _row([
                  _field('stopDelay', 'Session hour (min)'),
                  _field('stopBreak', 'Rest before restart (min)'),
                  _field('maxCycles', 'Max checks (0 = endless)', digits: true),
                  _field('keepalive', 'Keepalive (min, 0 = off)'),
                  _field('loops', 'Loops (0 = endless)', digits: true),
                ]),
                const SizedBox(height: 4),
                _switches([
                  ('Leave the codespace running', _noStop, (v) => _noStop = v),
                  (
                    'Refresh only what GitHub stopped',
                    _refresh,
                    (v) => _refresh = v,
                  ),
                ]),
                const SizedBox(height: 4),
                Text(
                  'Every cycle stops the codespaces after the session hour, '
                  'rests, then releases the shared rows back to free so the '
                  'next cycle/Run scans and claims again. Keepalive touches '
                  'each codespace every N minutes to hold GitHub\'s default '
                  '30-minute idle timeout off (must be shorter than the '
                  'session hour). Refresh and "leave running" contradict each '
                  'other.',
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              ],
            ),
          ),
              ],
            ),
          ),
        ),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLow,
            border: Border(
              top: BorderSide(
                color: scheme.outlineVariant.withValues(alpha: 0.7),
              ),
            ),
          ),
          child: Row(
            children: [
              Expanded(
                child: _error != null
                    ? Text(
                        _error!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: scheme.error,
                          fontWeight: FontWeight.w600,
                        ),
                      )
                    : Text(
                        'Changes apply to the next fetch, claim or run. Save '
                        'writes settings.json in the app data folder.',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              height: 1.35,
                            ),
                      ),
              ),
              const SizedBox(width: 12),
              OutlinedButton.icon(
                onPressed: _saving ? null : () => _reset(app),
                icon: const Icon(Icons.restore_rounded, size: 18),
                label: const Text('Restore defaults'),
              ),
              const SizedBox(width: 10),
              FilledButton.icon(
                onPressed: _saving ? null : () => _save(app),
                icon: _saving
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.save_outlined, size: 18),
                label: const Text('Save settings'),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _row(List<Widget> children) {
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 720) {
          return Column(
            children: [
              for (final child in children) ...[
                child,
                const SizedBox(height: 12),
              ],
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var index = 0; index < children.length; index++) ...[
              if (index > 0) const SizedBox(width: 12),
              Expanded(child: children[index]),
            ],
          ],
        );
      },
    );
  }

  Widget _field(
    String key,
    String label, {
    String? hint,
    String? helper,
    bool digits = false,
    bool obscure = false,
  }) {
    return TextField(
      controller: _fields[key],
      keyboardType: digits ? TextInputType.number : TextInputType.text,
      obscureText: obscure,
      inputFormatters: digits ? [FilteringTextInputFormatter.digitsOnly] : null,
      style: const TextStyle(fontFamily: 'Consolas', fontSize: 13),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        helperText: helper,
      ),
    );
  }

  Widget _dropdown<T>({
    required String label,
    required T value,
    required List<T> values,
    required String Function(T value) labelOf,
    required ValueChanged<T> onChanged,
  }) {
    return DropdownButtonFormField<T>(
      initialValue: value,
      isExpanded: true,
      decoration: InputDecoration(labelText: label, isDense: true),
      items: [
        for (final item in values)
          DropdownMenuItem(
            value: item,
            child: Text(labelOf(item), overflow: TextOverflow.ellipsis),
          ),
      ],
      onChanged: (next) {
        if (next != null) {
          onChanged(next);
        }
      },
    );
  }

  Widget _switches(List<(String, bool, ValueChanged<bool>)> items) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth < 290 ? constraints.maxWidth : 290.0;
        return Wrap(
          spacing: 20,
          runSpacing: 4,
          children: [
            for (final (label, value, onChanged) in items)
              SizedBox(
                width: width,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Switch(
                      value: value,
                      onChanged: (next) => setState(() => onChanged(next)),
                    ),
                    const SizedBox(width: 6),
                    Flexible(child: Text(label)),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}
