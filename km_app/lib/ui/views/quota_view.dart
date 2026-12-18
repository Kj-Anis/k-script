/// The shared quota journal: which account is blocked and until when.
library;

import 'package:flutter/material.dart';

import '../../models/app_settings.dart';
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
      listenable: app.run,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;
        final needle = _search.text.trim().toLowerCase();
        final entries = [
          for (final entry in app.quota.entries)
            if (needle.isEmpty ||
                entry.key.toLowerCase().contains(needle) ||
                entry.account.toLowerCase().contains(needle) ||
                entry.note.toLowerCase().contains(needle))
              entry,
        ];

        final resetLabel = app.settings.source == AccountSourceKind.appwrite
            ? app.accounts.fleetResetLabel
            : app.quota.nextReset;

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              StatGrid(
                children: [
                  StatTile(
                    label: 'Journal entries',
                    value: '${app.quota.entries.length}',
                    caption: app.quota.jsonFile.uri.pathSegments.last,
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
                title: 'Quota journal',
                subtitle: 'JSON is the source of truth; the CSV is rewritten for '
                    'the browser GUI. A block clears itself on the first of the '
                    'month.',
                trailing: Wrap(
                  spacing: 8,
                  children: [
                    IconButton(
                      tooltip: 'Reload the quota files',
                      icon: const Icon(Icons.refresh_rounded),
                      onPressed: () => app.refreshAccounts(),
                    ),
                    SizedBox(
                      width: 230,
                      child: TextField(
                        controller: _search,
                        onChanged: (_) => setState(() {}),
                        decoration: InputDecoration(
                          isDense: true,
                          hintText: 'Filter entries',
                          prefixIcon:
                              const Icon(Icons.search_rounded, size: 20),
                        ),
                      ),
                    ),
                  ],
                ),
                child: app.quota.isEmpty
                    ? const EmptyState(
                        icon: Icons.receipt_long_outlined,
                        title: 'No quota recorded',
                        message: 'The journal fills up during a run: every '
                            'account that runs out of monthly quota is written '
                            'here with the date it may run again.',
                      )
                    : Column(
                        children: [
                          _Header(),
                          const SizedBox(height: 4),
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 560),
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
                      ),
              ),
              if (app.quota.loadError != null) ...[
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
