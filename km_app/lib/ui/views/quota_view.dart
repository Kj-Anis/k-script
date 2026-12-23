/// Quota state: read straight from the Turso fleet rows for the fleet source,
/// or from the legacy local quota journal for the token-file source.
library;

import 'package:flutter/material.dart';

import '../../core/clock.dart';
import '../../models/fleet_row.dart';
import '../../models/quota_entry.dart';
import '../app_scope.dart';
import '../widgets/empty_state.dart';
import '../widgets/panel.dart';
import '../widgets/stat_grid.dart';
import '../widgets/stat_tile.dart';
import '../widgets/status_chip.dart';

class QuotaView extends StatefulWidget {
  const QuotaView({super.key});

  @override
  State<QuotaView> createState() => _QuotaViewState();
}

class _QuotaViewState extends State<QuotaView> {
  final TextEditingController _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);

    return ListenableBuilder(
      listenable: Listenable.merge([app.run, app.accounts]),
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        final fleetMode = app.settings.usesFleetTable;
        final needle = _search.text.trim().toLowerCase();
        final entries = fleetMode
            ? const <QuotaEntry>[]
            : [
                for (final entry in app.quota.entries)
                  if (needle.isEmpty ||
                      entry.key.toLowerCase().contains(needle) ||
                      entry.account.toLowerCase().contains(needle) ||
                      entry.note.toLowerCase().contains(needle))
                    entry,
              ];
        final fleetRows = fleetMode
            ? [
                for (final row in app.accounts.fleet.outOfQuota)
                  if (needle.isEmpty ||
                      row.id.toLowerCase().contains(needle) ||
                      row.login.toLowerCase().contains(needle) ||
                      row.lastResult.toLowerCase().contains(needle))
                    row,
              ]
            : const <FleetRow>[];

        final resetLabel = fleetMode
            ? app.accounts.fleetResetLabel
            : app.quota.nextReset;
        final entryCount = fleetMode
            ? app.accounts.fleet.outOfQuota.length
            : app.quota.entries.length;

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              StatGrid(
                children: [
                  StatTile(
                    label: fleetMode ? 'Fleet out of quota' : 'Journal entries',
                    value: fleetMode
                        ? '${app.accounts.outOfQuotaCount}'
                        : '$entryCount',
                    caption: fleetMode
                        ? 'Turso github_accounts'
                        : app.quota.jsonFile.uri.pathSegments.last,
                    icon: Icons.receipt_long_outlined,
                  ),
                  StatTile(
                    label: 'Out of quota',
                    value: '${app.accounts.outOfQuotaCount}',
                    caption: 'of ${app.accounts.active.length} loaded',
                    icon: Icons.hourglass_bottom_rounded,
                    tone: const Color(0xFFD68A12),
                  ),
                  StatTile(
                    label: 'Next reset',
                    value: resetLabel ?? 'not before next month',
                    caption: 'Quota returns on the 1st',
                    icon: Icons.event_available_outlined,
                  ),
                  StatTile(
                    label: 'Internet clock',
                    value: app.clock.stamp(),
                    caption: app.clock.isSynced
                        ? 'synced from GitHub'
                        : 'device clock (not synced)',
                    icon: Icons.schedule_rounded,
                  ),
                ],
              ),
              const SizedBox(height: 18),
              Panel(
                title: fleetMode ? 'Fleet quota (Turso)' : 'Quota journal',
                subtitle: fleetMode
                    ? 'Fetched directly from the Turso fleet table '
                        '(github_accounts.quota / resetAt). No local JSON file '
                        'is read or written.'
                    : 'JSON is the source of truth; the CSV is rewritten for '
                        'the browser GUI. A block clears itself on the first of '
                        'the month.',
                trailing: Wrap(
                  spacing: 8,
                  children: [
                    IconButton(
                      tooltip: fleetMode
                          ? 'Fetch the fleet table'
                          : 'Reload the quota files',
                      icon: const Icon(Icons.refresh_rounded),
                      onPressed: fleetMode
                          ? () => app.fetchFleet()
                          : () => app.refreshAccounts(),
                    ),
                    SizedBox(
                      width: 230,
                      child: TextField(
                        controller: _search,
                        onChanged: (_) => setState(() {}),
                        decoration: const InputDecoration(
                          isDense: true,
                          hintText: 'Filter entries',
                          prefixIcon:
                              Icon(Icons.search_rounded, size: 20),
                        ),
                      ),
                    ),
                  ],
                ),
                child: fleetMode
                    ? (fleetRows.isEmpty
                        ? EmptyState(
                            icon: Icons.receipt_long_outlined,
                            title: friendlyEmptyTitle(needle.isNotEmpty),
                            message: needle.isNotEmpty
                                ? 'Nothing matched the filter.'
                                : 'Every free fleet row currently has quota. '
                                    'Rows with quota=no and resetAt appear '
                                    'here until the reset date.',
                          )
                        : Column(
                            children: [
                              _Header(),
                              const SizedBox(height: 4),
                              ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxHeight: 560),
                                child: ListView.separated(
                                  shrinkWrap: true,
                                  itemCount: fleetRows.length,
                                  separatorBuilder: (_, _) => Divider(
                                    height: 1,
                                    color: scheme.outlineVariant
                                        .withValues(alpha: 0.45),
                                  ),
                                  itemBuilder: (context, index) =>
                                      _FleetQuotaRow(row: fleetRows[index]),
                                ),
                              ),
                            ],
                          ))
                    : (app.quota.entries.isEmpty
                        ? const EmptyState(
                            icon: Icons.receipt_long_outlined,
                            title: 'No quota recorded',
                            message: 'The journal fills up during a run: every '
                                'account that runs out of monthly quota is '
                                'written here with the date it may run again.',
                          )
                        : Column(
                            children: [
                              _Header(),
                              const SizedBox(height: 4),
                              ConstrainedBox(
                                constraints:
                                    const BoxConstraints(maxHeight: 560),
                                child: ListView.separated(
                                  shrinkWrap: true,
                                  itemCount: entries.length,
                                  separatorBuilder: (_, _) => Divider(
                                    height: 1,
                                    color: scheme.outlineVariant
                                        .withValues(alpha: 0.45),
                                  ),
                                  itemBuilder: (context, index) =>
                                      _EntryRow(entry: entries[index]),
                                ),
                              ),
                            ],
                          )),
              ),
              if (!fleetMode && app.quota.loadError != null) ...[
                const SizedBox(height: 14),
                Text(
                  app.quota.loadError!,
                  style: TextStyle(color: scheme.error),
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

String friendlyEmptyTitle(bool filtered) =>
    filtered ? 'Nothing matched' : 'No account is out of quota';

class _Header extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.labelSmall?.copyWith(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.6,
        );
    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Expanded(flex: 2, child: Text('KEY', style: style)),
          Expanded(flex: 3, child: Text('GITHUB ACCOUNT', style: style)),
          Expanded(flex: 4, child: Text('STATE', style: style)),
          Expanded(flex: 3, child: Text('CHECKED', style: style)),
          Expanded(flex: 5, child: Text('NOTE', style: style)),
        ],
      ),
    );
  }
}

class _FleetQuotaRow extends StatelessWidget {
  const _FleetQuotaRow({required this.row});

  final FleetRow row;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mono = TextStyle(
      fontFamily: 'Consolas',
      fontSize: 12.5,
      color: scheme.onSurfaceVariant,
    );
    final reset = row.resetAt;
    final state = reset == null
        ? 'no quota'
        : 'no quota until ${formatDate(reset.toLocal())}';
    final lastRun = row.lastRunAt;
    final checked = lastRun == null ? '-' : formatStamp(lastRun.toLocal());

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Text(
              row.id,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: mono,
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              row.login.isEmpty ? '-' : row.login,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          Expanded(
            flex: 4,
            child: Align(
              alignment: Alignment.centerLeft,
              child: StatusChip(
                label: state,
                tone: StatusTone.warning,
                icon: Icons.hourglass_bottom_rounded,
              ),
            ),
          ),
          Expanded(
            flex: 3,
            child: Tooltip(
              message: checked,
              child: Text(
                checked,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: mono,
              ),
            ),
          ),
          Expanded(
            flex: 5,
            child: Text(
              row.lastResult.isEmpty ? '-' : row.lastResult,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.35,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

class _EntryRow extends StatelessWidget {
  const _EntryRow({required this.entry});

  final QuotaEntry entry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mono = TextStyle(
      fontFamily: 'Consolas',
      fontSize: 12.5,
      color: scheme.onSurfaceVariant,
    );
    final blocked = entry.blocked;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Text(
              entry.key,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: mono,
            ),
          ),
          Expanded(
            flex: 3,
            child: Text(
              entry.account.isEmpty ? '-' : entry.account,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          Expanded(
            flex: 4,
            child: Align(
              alignment: Alignment.centerLeft,
              child: blocked
                  ? StatusChip(
                      label: entry.display,
                      tone: StatusTone.warning,
                      icon: Icons.hourglass_bottom_rounded,
                    )
                  : StatusChip(
                      label: entry.display,
                      tone: entry.quota == 'ok'
                          ? StatusTone.success
                          : StatusTone.neutral,
                    ),
            ),
          ),
          Expanded(
            flex: 3,
            child: Tooltip(
              message: entry.checkedAt.isEmpty ? '-' : entry.checkedAt,
              child: Text(
                entry.checkedAt.isEmpty ? '-' : entry.checkedAt,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: mono,
              ),
            ),
          ),
          Expanded(
            flex: 5,
            child: Text(
              entry.note.isEmpty ? '-' : entry.note,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.35,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}
