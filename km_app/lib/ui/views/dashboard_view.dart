/// The dashboard: account count, mode, run/stop, live progress and the table of
/// accounts handled in the current run.
library;

import 'dart:async';

import 'package:flutter/material.dart';

import '../../controllers/app_controller.dart';
import '../../core/clock.dart';
import '../../core/format.dart';
import '../../models/app_settings.dart';
import '../../models/codespace_state.dart';
import '../../models/round_row.dart';
import '../../models/run_mode.dart';
import '../../models/run_status.dart';
import '../../ui/app_scope.dart';
import '../../ui/widgets/account_count_field.dart';
import '../../ui/widgets/empty_state.dart';
import '../../ui/widgets/log_console.dart';
import '../../ui/widgets/panel.dart';
import '../../ui/widgets/stat_grid.dart';
import '../../ui/widgets/stat_tile.dart';
import '../../ui/widgets/status_chip.dart';

class DashboardView extends StatelessWidget {
  const DashboardView({
    super.key,
    required this.mode,
    required this.onModeChanged,
    required this.onRun,
    required this.onStop,
    required this.onOpenLogs,
  });

  final RunMode mode;
  final ValueChanged<RunMode> onModeChanged;
  final VoidCallback onRun;
  final VoidCallback onStop;
  final VoidCallback onOpenLogs;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);

    return ListenableBuilder(
      listenable: Listenable.merge([app.run, app.accounts]),
      builder: (context, _) {
        final accounts = app.accounts;
        final config = app.settings.config;
        final eligible = accounts.eligible;
        final resetLabel = app.settings.usesFleetTable
            ? accounts.fleetResetLabel
            : app.quota.nextReset;

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _Hero(
                app: app,
                mode: mode,
                onModeChanged: onModeChanged,
                onRun: onRun,
                onStop: onStop,
                eligibleCount: eligible.length,
              ),
              if (app.settings.usesFleetTable) ...[
                const SizedBox(height: 18),
                _FleetPanel(app: app),
              ],
              const SizedBox(height: 18),
              StatGrid(
                children: [
                  StatTile(
                    label: 'Ready to run',
                    value: '${eligible.length}',
                    caption: '${accounts.active.length} loaded, '
                        '${accounts.blockedCount} blocked',
                    icon: Icons.bolt_rounded,
                  ),
                  StatTile(
                    label: 'Out of quota',
                    value: '${accounts.outOfQuotaCount}',
                    caption: resetLabel == null
                        ? 'no saved block'
                        : 'until $resetLabel',
                    icon: Icons.hourglass_bottom_rounded,
                    tone: const Color(0xFFD68A12),
                  ),
                  StatTile(
                    label: 'Parallel starts',
                    value: '${config.parallel}',
                    caption: '${config.gap.label} apart',
                    icon: Icons.call_split_rounded,
                  ),
                  StatTile(
                    label: 'Session hour',
                    value: '${number(config.stopDelayMinutes)} min',
                    caption: 'rest ${number(config.stopBreakMinutes)} min '
                        'before a fresh session',
                    icon: Icons.timer_outlined,
                  ),
                ],
              ),
              const SizedBox(height: 18),
              _ProgressPanel(app: app),
              const SizedBox(height: 18),
              _RunTable(app: app),
              const SizedBox(height: 18),
              Panel(
                title: 'Live log',
                subtitle: 'The tail of the pipeline output; the Logs page keeps '
                    'everything.',
                trailing: TextButton.icon(
                  onPressed: onOpenLogs,
                  icon: const Icon(Icons.open_in_new_rounded, size: 16),
                  label: const Text('All logs'),
                ),
                child: LogConsole(
                  logs: app.logs,
                  height: 196,
                  compact: true,
                  tail: 40,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Hero extends StatelessWidget {
  const _Hero({
    required this.app,
    required this.mode,
    required this.onModeChanged,
    required this.onRun,
    required this.onStop,
    required this.eligibleCount,
  });

  final AppController app;
  final RunMode mode;
  final ValueChanged<RunMode> onModeChanged;
  final VoidCallback onRun;
  final VoidCallback onStop;
  final int eligibleCount;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final run = app.run;
    final busy = run.isRunning;
    final count = app.settings.config.accountLimit;

    return Panel(
      padding: const EdgeInsets.fromLTRB(24, 22, 24, 24),
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          scheme.primary.withValues(alpha: dark ? 0.22 : 0.14),
          const Color(0xFF23D3A2).withValues(alpha: dark ? 0.08 : 0.06),
          scheme.surfaceContainerLow.withValues(alpha: 0.0),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'FLEET RUNNER',
                      style: Theme.of(context).textTheme.labelSmall?.copyWith(
                            color: scheme.primary,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 1.6,
                          ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Run the fleet',
                      style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.8,
                          ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      mode.description,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                            height: 1.45,
                          ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 16),
              StatusChip(
                label: run.status.label,
                tone: switch (run.status) {
                  RunStatus.idle => StatusTone.neutral,
                  RunStatus.preparing => StatusTone.info,
                  RunStatus.running => StatusTone.success,
                  RunStatus.stopping => StatusTone.warning,
                  RunStatus.done => StatusTone.success,
                  RunStatus.stopped => StatusTone.warning,
                  RunStatus.failed => StatusTone.danger,
                },
              ),
            ],
          ),
          const SizedBox(height: 20),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerLow.withValues(
                alpha: dark ? 0.6 : 0.8,
              ),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: scheme.outlineVariant.withValues(alpha: 0.6),
              ),
            ),
            child: Wrap(
              spacing: 14,
              runSpacing: 14,
              crossAxisAlignment: WrapCrossAlignment.end,
              children: [
                SizedBox(
                  width: 238,
                  child: DropdownButtonFormField<RunMode>(
                    initialValue: mode,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'What to do',
                      isDense: true,
                    ),
                    items: [
                      for (final option in RunMode.values)
                        DropdownMenuItem(
                          value: option,
                          child:
                              Text(option.label, overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: busy
                        ? null
                        : (value) {
                            if (value != null) {
                              onModeChanged(value);
                            }
                          },
                  ),
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Accounts to run',
                      style: Theme.of(context).textTheme.labelMedium?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                    ),
                    const SizedBox(height: 6),
                    AccountCountField(
                      value: count,
                      enabled: !busy,
                      max: 999,
                      onChanged: (value) => app.setAccountLimit(value),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      count == 0
                          ? 'all $eligibleCount eligible account(s)'
                          : 'first ${count > eligibleCount ? eligibleCount : count} '
                              'of $eligibleCount eligible account(s)',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                    ),
                  ],
                ),
                FilledButton.icon(
                  onPressed: busy ? null : onRun,
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: Text(mode == RunMode.quotaScan ? 'Scan now' : 'Run'),
                ),
                OutlinedButton.icon(
                  onPressed: busy ? onStop : null,
                  icon: const Icon(Icons.stop_rounded),
                  label: const Text('Stop'),
                ),
              ],
            ),
          ),
          if (run.error != null) ...[
            const SizedBox(height: 16),
            _Banner(
              icon: Icons.error_outline_rounded,
              color: scheme.error,
              text: run.error!,
            ),
          ] else if (run.summary != null) ...[
            const SizedBox(height: 16),
            _Banner(
              icon: Icons.flag_outlined,
              color: const Color(0xFF19B98A),
              text: run.summary!,
            ),
          ],
        ],
      ),
    );
  }
}

/// The state of the shared Appwrite table: how many accounts are free, busy,
/// out of quota or parked, and when the next quota reset happens.
class _FleetPanel extends StatelessWidget {
  const _FleetPanel({required this.app});

  final AppController app;

  String _resetLabel() {
    final dates = [
      for (final row in app.accounts.fleet.outOfQuota)
        if (row.resetAt != null) row.resetAt!,
    ]..sort();
    if (dates.isEmpty) {
      return 'No account is waiting for a monthly reset.';
    }
    return 'The next monthly reset is ${formatDate(dates.first.toLocal())}; '
        'those accounts stay free but unused until then.';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accounts = app.accounts;
    final snapshot = accounts.fleet;
    final isTurso = app.settings.source == AccountSourceKind.turso;
    final config = app.settings.fleetConfig;

    return Panel(
      title: 'Shared fleet table',
      subtitle: isTurso
          ? 'Turso · ${app.settings.turso.databaseUrl}'
              ' · this PC claims as "${app.machineName}"'
              ' · ${snapshot.total} row(s)'
          : '${config.databaseId}/${config.collectionId} · project '
              '${config.projectId}${config.fallbackProjectLabel}'
              ' · this PC claims as "${app.machineName}"'
              ' · ${snapshot.total} row(s)',
      trailing: OutlinedButton.icon(
        onPressed: accounts.fetching ? null : () => app.fetchAppwrite(),
        icon: accounts.fetching
            ? const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.refresh_rounded, size: 18),
        label: const Text('Fetch'),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (snapshot.error != null) ...[
            Text(
              snapshot.error!,
              style: TextStyle(color: scheme.error, height: 1.4),
            ),
            const SizedBox(height: 12),
          ],
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              StatusChip(
                label: '${snapshot.ready.length} free to claim',
                tone: StatusTone.success,
                icon: Icons.check_circle_outline_rounded,
              ),
              StatusChip(
                label: '${snapshot.inUse.length} in use',
                tone: StatusTone.info,
                icon: Icons.lock_clock_outlined,
              ),
              StatusChip(
                label: '${snapshot.outOfQuota.length} out of quota',
                tone: StatusTone.warning,
                icon: Icons.hourglass_bottom_rounded,
              ),
              StatusChip(
                label: '${snapshot.suspended.length} suspended',
                tone: StatusTone.danger,
                icon: Icons.block_rounded,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            _resetLabel(),
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.4,
                ),
          ),
        ],
      ),
    );
  }
}

class _ProgressPanel extends StatelessWidget {
  const _ProgressPanel({required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) {
    final run = app.run;
    final progress = run.progress;
    final scheme = Theme.of(context).colorScheme;

    return Panel(
      title: 'Progress',
      subtitle: progress.isIdle
          ? 'No run in this session yet.'
          : '${progress.phase.isEmpty ? 'working' : progress.phase}'
              '${progress.startedAt == null ? '' : ' · started '
                  '${formatClock(progress.startedAt!.toLocal())}'}',
      trailing: _ElapsedText(
        startedAt: progress.startedAt,
        finishedAt: progress.finishedAt,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                progress.label,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontFamily: 'Consolas',
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: LinearProgressIndicator(
                  value: progress.total == 0 ? 0 : progress.fraction,
                  minHeight: 8,
                  borderRadius: BorderRadius.circular(99),
                ),
              ),
              const SizedBox(width: 12),
              Text(
                '${(progress.fraction * 100).round()}%',
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontFamily: 'Consolas',
                    ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 10,
            runSpacing: 8,
            children: [
              StatusChip(
                label: '${progress.ok} ok',
                tone: StatusTone.success,
                icon: Icons.check_circle_outline_rounded,
              ),
              StatusChip(
                label: '${progress.failed} failed',
                tone: StatusTone.danger,
                icon: Icons.error_outline_rounded,
              ),
              StatusChip(
                label: '${progress.quota} out of quota',
                tone: StatusTone.warning,
                icon: Icons.hourglass_bottom_rounded,
              ),
              StatusChip(
                label: '${progress.remaining} remaining',
                tone: StatusTone.neutral,
                icon: Icons.pending_outlined,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _RunTable extends StatelessWidget {
  const _RunTable({required this.app});

  final AppController app;

  @override
  Widget build(BuildContext context) {
    final rows = app.run.rows;
    final scheme = Theme.of(context).colorScheme;

    return Panel(
      title: 'Accounts in this run',
      subtitle: rows.isEmpty
          ? 'Run an account list to populate this table.'
          : '${rows.length} account(s) reported by the deploy pass and the '
              'session-hour round.',
      child: rows.isEmpty
          ? const EmptyState(
              icon: Icons.dns_outlined,
              title: 'Nothing here yet',
              message: 'Start a deploy, a refresh or a quota scan. The table '
                  'then shows each account, its codespace, the counters of the '
                  'round and the next check time.',
            )
          : Column(
              children: [
                _TableHeader(),
                const SizedBox(height: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 380),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: rows.length,
                    separatorBuilder: (_, _) => Divider(
                      height: 1,
                      color: scheme.outlineVariant.withValues(alpha: 0.45),
                    ),
                    itemBuilder: (context, index) {
                      return _AccountRowWidget(row: rows[index]);
                    },
                  ),
                ),
              ],
            ),
    );
  }
}

class _TableHeader extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelSmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.6,
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 6, top: 2),
      child: Row(
        children: [
          Expanded(flex: 3, child: Text('ACCOUNT', style: style)),
          Expanded(flex: 4, child: Text('CODESPACE', style: style)),
          Expanded(flex: 2, child: Text('STATE', style: style)),
          Expanded(flex: 1, child: Text('CHK', style: style, textAlign: TextAlign.right)),
          Expanded(flex: 1, child: Text('OK', style: style, textAlign: TextAlign.right)),
          Expanded(flex: 1, child: Text('FAIL', style: style, textAlign: TextAlign.right)),
          Expanded(flex: 2, child: Text('NEXT', style: style)),
          Expanded(flex: 4, child: Text('RESULT', style: style)),
        ],
      ),
    );
  }
}

class _AccountRowWidget extends StatelessWidget {
  const _AccountRowWidget({required this.row});

  final AccountRoundRow row;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mono = Theme.of(context).textTheme.bodySmall?.copyWith(
          fontFamily: 'Consolas',
          color: scheme.onSurfaceVariant,
        );

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Expanded(
            flex: 3,
            child: Text(
              row.login,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          Expanded(
            flex: 4,
            child: Text(
              row.codespace.isEmpty ? '-' : row.codespace,
              overflow: TextOverflow.ellipsis,
              style: mono,
            ),
          ),
          Expanded(flex: 2, child: _StateChip(state: row.state)),
          Expanded(
            flex: 1,
            child: Text('${row.checks}', textAlign: TextAlign.right, style: mono),
          ),
          Expanded(
            flex: 1,
            child: Text('${row.deploys}', textAlign: TextAlign.right, style: mono),
          ),
          Expanded(
            flex: 1,
            child: Text('${row.failures}', textAlign: TextAlign.right, style: mono),
          ),
          Expanded(
            flex: 2,
            child: Text(
              row.next == null ? '-' : formatClock(row.next!.toLocal()),
              style: mono,
            ),
          ),
          Expanded(
            flex: 4,
            child: Text(
              row.result,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: row.result.startsWith('FAILED') ||
                        row.quota.isNotEmpty
                    ? scheme.error
                    : scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _StateChip extends StatelessWidget {
  const _StateChip({required this.state});

  final CodespaceState state;

  @override
  Widget build(BuildContext context) {
    if (state == CodespaceState.unknown) {
      return Text(
        '-',
        style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
      );
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: StatusChip(
        label: state.label,
        tone: state == CodespaceState.available
            ? StatusTone.success
            : state.isDead
                ? StatusTone.danger
                : state.isPending
                    ? StatusTone.info
                    : StatusTone.neutral,
      ),
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.icon, required this.color, required this.text});

  final IconData icon;
  final Color color;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: color,
                    fontWeight: FontWeight.w600,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ElapsedText extends StatefulWidget {
  const _ElapsedText({this.startedAt, this.finishedAt});

  final DateTime? startedAt;
  final DateTime? finishedAt;

  @override
  State<_ElapsedText> createState() => _ElapsedTextState();
}

class _ElapsedTextState extends State<_ElapsedText> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.finishedAt == null && widget.startedAt != null) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final started = widget.startedAt;
    if (started == null) {
      return const SizedBox.shrink();
    }
    final end = widget.finishedAt ?? DateTime.now().toUtc();
    return Text(
      formatDuration(end.difference(started)),
      style: Theme.of(context).textTheme.labelLarge?.copyWith(
            fontFamily: 'Consolas',
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
    );
  }
}
