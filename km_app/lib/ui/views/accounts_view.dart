/// The account list: token file or Appwrite, with search, add and remove.
library;

import 'package:flutter/material.dart';

import '../../controllers/app_controller.dart';
import '../../core/clock.dart';
import '../../core/format.dart';
import '../../models/account.dart';
import '../../models/app_settings.dart';
import '../../models/fleet_row.dart';
import '../../models/fleet_status.dart';
import '../app_scope.dart';
import '../dialogs/appwrite_dialog.dart';
import '../dialogs/token_dialog.dart';
import '../dialogs/turso_dialog.dart';
import '../widgets/empty_state.dart';
import '../widgets/panel.dart';
import '../widgets/status_chip.dart';

class AccountsView extends StatefulWidget {
  const AccountsView({super.key});

  @override
  State<AccountsView> createState() => _AccountsViewState();
}

class _AccountsViewState extends State<AccountsView> {
  final TextEditingController _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _search.text = AppScope.read(context).accounts.search;
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _snack(String message, {bool error = false}) {
    if (!mounted) {
      return;
    }
    final scheme = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      backgroundColor: error ? scheme.error : null,
    ));
  }

  Future<void> _openAppwrite(AppController app, {bool fetch = false}) async {
    await showDialog<void>(
      context: context,
      builder: (context) => AppwriteDialog(
        onSaved: fetch
            ? () async {
                await app.fetchAppwrite();
                if (!mounted) {
                  return;
                }
                final error = app.accounts.error;
                if (error != null) {
                  _snack(error, error: true);
                }
              }
            : null,
      ),
    );
  }

  Future<void> _openTurso(AppController app, {bool fetch = false}) async {
    await showDialog<void>(
      context: context,
      builder: (context) => TursoDialog(
        onSaved: fetch
            ? () async {
                await app.fetchAppwrite();
                if (!mounted) {
                  return;
                }
                final error = app.accounts.error;
                if (error != null) {
                  _snack(error, error: true);
                }
              }
            : null,
      ),
    );
  }

  Future<void> _fetch(AppController app) async {
    if (!app.settings.fleetConfig.isConfigured) {
      if (app.settings.source == AccountSourceKind.turso) {
        await _openTurso(app, fetch: true);
      } else {
        await _openAppwrite(app, fetch: true);
      }
      return;
    }
    await app.fetchAppwrite();
    if (!mounted) {
      return;
    }
    final error = app.accounts.error;
    if (error != null) {
      _snack(error, error: true);
    }
  }

  Future<void> _remove(AppController app, Account account) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove this account?'),
        content: Text(
          '${account.login.isEmpty ? account.key : account.login} is removed '
          'from the token file. The GitHub token itself is not revoked, only '
          'forgotten here.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed == true) {
      await app.removeAccount(account);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final accounts = app.accounts;
    final scheme = Theme.of(context).colorScheme;

    return ListenableBuilder(
      listenable: accounts,
      builder: (context, _) {
        final rows = accounts.filtered;
        final busy = accounts.fetching || accounts.loading;

        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 32),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Panel(
                title: 'Where the accounts come from',
                subtitle: 'Pick the shared token file, or read the fleet table in '
                    'Appwrite or Turso. With a fleet table, a run claims free '
                    'accounts and gives them back when it is done, so several '
                    'PCs can work from the same table.',
                trailing: StatusChip(
                  label: '${accounts.active.length} loaded',
                  tone: StatusTone.info,
                  icon: Icons.people_alt_outlined,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SegmentedButton<AccountSourceKind>(
                      segments: const [
                        ButtonSegment(
                          value: AccountSourceKind.tokenFile,
                          icon: Icon(Icons.description_outlined, size: 18),
                          label: Text('Token file'),
                        ),
                        ButtonSegment(
                          value: AccountSourceKind.appwrite,
                          icon: Icon(Icons.cloud_outlined, size: 18),
                          label: Text('Appwrite'),
                        ),
                        ButtonSegment(
                          value: AccountSourceKind.turso,
                          icon: Icon(Icons.storage_rounded, size: 18),
                          label: Text('Turso'),
                        ),
                      ],
                      selected: {accounts.source},
                      onSelectionChanged: (value) =>
                          app.setSource(value.first),
                    ),
                    const SizedBox(height: 14),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainer,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: scheme.outlineVariant.withValues(alpha: 0.5),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            accounts.source == AccountSourceKind.tokenFile
                                ? Icons.description_outlined
                                : accounts.source == AccountSourceKind.turso
                                    ? Icons.storage_rounded
                                    : Icons.cloud_outlined,
                            size: 16,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              accounts.source == AccountSourceKind.tokenFile
                                  ? app.tokenStore.file.path
                                  : accounts.source == AccountSourceKind.turso
                                      ? (app.settings.turso.isConfigured
                                          ? app.settings.turso.databaseUrl
                                          : 'The Turso connection is not configured yet.')
                                      : (app.settings.appwrite.isConfigured
                                          ? '${app.settings.appwrite.normalizedEndpoint} · '
                                              'project ${app.settings.appwrite.projectId}'
                                              '${app.settings.appwrite.fallbackProjectLabel} · '
                                              'database ${app.settings.appwrite.databaseId} · '
                                              'table ${app.settings.appwrite.collectionId}'
                                          : 'The Appwrite connection is not configured yet.'),
                              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                    fontFamily: 'Consolas',
                                    height: 1.4,
                                  ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (accounts.source != AccountSourceKind.tokenFile &&
                        accounts.fleet.rows.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          StatusChip(
                            label: '${accounts.fleet.ready.length} free',
                            tone: StatusTone.success,
                            icon: Icons.check_circle_outline_rounded,
                          ),
                          StatusChip(
                            label: '${accounts.fleet.inUse.length} in use',
                            tone: StatusTone.info,
                            icon: Icons.lock_clock_outlined,
                          ),
                          StatusChip(
                            label:
                                '${accounts.fleet.outOfQuota.length} out of quota',
                            tone: StatusTone.warning,
                            icon: Icons.hourglass_bottom_rounded,
                          ),
                          StatusChip(
                            label: '${accounts.fleet.suspended.length} suspended',
                            tone: StatusTone.danger,
                            icon: Icons.block_rounded,
                          ),
                          if (app.settings.liveUpdates)
                            StatusChip(
                              label: app.liveConnected ? 'live' : 'offline',
                              tone: app.liveConnected
                                  ? StatusTone.success
                                  : StatusTone.warning,
                              icon: app.liveConnected
                                  ? Icons.bolt_rounded
                                  : Icons.bolt_outlined,
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'This PC claims as "${app.machineName}". A claim left '
                        'behind by a crashed PC is taken over after '
                        '${app.settings.fleetStaleHours} h.',
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              height: 1.4,
                            ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 10,
                      runSpacing: 10,
                      children: [
                        OutlinedButton.icon(
                          onPressed: busy ? null : () => app.refreshAccounts(),
                          icon: busy
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child:
                                      CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Reload'),
                        ),
                        OutlinedButton.icon(
                          onPressed: busy
                              ? null
                              : () => accounts.source == AccountSourceKind.turso
                                  ? _openTurso(app)
                                  : _openAppwrite(app),
                          icon: const Icon(Icons.settings_outlined, size: 18),
                          label: Text(
                            accounts.source == AccountSourceKind.turso
                                ? 'Turso settings'
                                : 'Appwrite settings',
                          ),
                        ),
                        FilledButton.icon(
                          onPressed: busy ? null : () => _fetch(app),
                          icon: const Icon(Icons.cloud_download_outlined,
                              size: 18),
                          label: Text(
                            accounts.source == AccountSourceKind.appwrite
                                ? 'Fetch from Appwrite'
                                : accounts.source == AccountSourceKind.turso
                                    ? 'Fetch from Turso'
                                    : 'Test Appwrite',
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: busy
                              ? null
                              : () async {
                                  final count =
                                      await accounts.importAppwriteToFile();
                                  _snack(count == 0
                                      ? 'The token file is already up to date.'
                                      : 'Saved ${plural(count, 'changed entry', 'changed entries')} to the token file.');
                                },
                          icon: const Icon(Icons.save_alt_rounded, size: 18),
                          label: const Text('Save to token file'),
                        ),
                        FilledButton.tonalIcon(
                          onPressed: busy
                              ? null
                              : () => showDialog<void>(
                                    context: context,
                                    builder: (context) => const TokenDialog(),
                                  ),
                          icon: const Icon(Icons.add_rounded, size: 18),
                          label: const Text('Add token'),
                        ),
                      ],
                    ),
                    if (accounts.error != null) ...[
                      const SizedBox(height: 14),
                      Text(
                        accounts.error!,
                        style: TextStyle(color: scheme.error, height: 1.4),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 18),
              Panel(
                title: 'Accounts',
                subtitle: '${accounts.active.length} in the selected source, '
                    '${accounts.outOfQuotaCount} out of quota'
                    '${accounts.search.trim().isEmpty ? '' : ' · ${rows.length} match the filter'}.',
                trailing: SizedBox(
                  width: 260,
                  child: TextField(
                    controller: _search,
                    onChanged: accounts.setSearch,
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'Filter by login, key or note',
                      prefixIcon: const Icon(Icons.search_rounded, size: 20),
                      suffixIcon: accounts.search.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear the filter',
                              icon: const Icon(Icons.close_rounded, size: 18),
                              onPressed: () {
                                _search.clear();
                                accounts.setSearch('');
                              },
                            ),
                    ),
                  ),
                ),
                child: accounts.loading
                    ? const Padding(
                        padding: EdgeInsets.symmetric(vertical: 40),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    : rows.isEmpty
                        ? EmptyState(
                            icon: Icons.people_outline_rounded,
                            title: accounts.active.isEmpty
                                ? 'No accounts loaded'
                                : 'Nothing matches the filter',
                            message: accounts.active.isEmpty
                                ? (accounts.source == AccountSourceKind.appwrite
                                    ? 'Configure the Appwrite connection and '
                                        'press "Fetch from Appwrite", or switch '
                                        'to the token file.'
                                    : accounts.source == AccountSourceKind.turso
                                        ? 'Configure the Turso connection and '
                                            'press "Fetch from Turso", or switch '
                                            'to the token file.'
                                        : 'The token file is empty or cannot be '
                                            'read. Add a token to create the first '
                                            'entry.')
                                : 'Change the filter or clear it.',
                            action: accounts.active.isEmpty
                                ? FilledButton.icon(
                                    onPressed: () => showDialog<void>(
                                      context: context,
                                      builder: (context) =>
                                          const TokenDialog(),
                                    ),
                                    icon: const Icon(Icons.add_rounded,
                                        size: 18),
                                    label: const Text('Add token'),
                                  )
                                : null,
                          )
                        : _AccountTable(
                            rows: rows,
                            blockedUntil: accounts.blockedUntil,
                            fleetRowOf: accounts.fleetRowOf,
                            showFleet:
                                accounts.source != AccountSourceKind.tokenFile,
                            onRemove: (account) => _remove(app, account),
                          ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _AccountTable extends StatelessWidget {
  const _AccountTable({
    required this.rows,
    required this.blockedUntil,
    required this.fleetRowOf,
    required this.showFleet,
    required this.onRemove,
  });

  final List<Account> rows;
  final String Function(Account account) blockedUntil;
  final FleetRow? Function(Account account) fleetRowOf;
  final bool showFleet;
  final void Function(Account account) onRemove;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final headerStyle = Theme.of(context).textTheme.labelSmall?.copyWith(
          color: scheme.onSurfaceVariant,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.6,
        );

    return Column(
      children: [
        Container(
          margin: const EdgeInsets.only(bottom: 4),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: scheme.surfaceContainer,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Row(
            children: [
              Expanded(flex: 3, child: Text('LOGIN', style: headerStyle)),
              Expanded(flex: 3, child: Text('KEY / PROFILE', style: headerStyle)),
              Expanded(flex: 4, child: Text('NOTE', style: headerStyle)),
              if (showFleet)
                Expanded(flex: 3, child: Text('STATUS', style: headerStyle)),
              Expanded(flex: 3, child: Text('QUOTA', style: headerStyle)),
              const SizedBox(width: 48),
            ],
          ),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 520),
          child: ListView.separated(
            shrinkWrap: true,
            itemCount: rows.length,
            separatorBuilder: (_, _) => Divider(
              height: 1,
              color: scheme.outlineVariant.withValues(alpha: 0.45),
            ),
            itemBuilder: (context, index) {
              final account = rows[index];
              final until = blockedUntil(account);
              final fleetRow = showFleet ? fleetRowOf(account) : null;
              final note = account.note;
              return Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: Text(
                        account.login.isEmpty ? '-' : account.login,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    Expanded(
                      flex: 3,
                      child: Text(
                        account.key,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontFamily: 'Consolas',
                          fontSize: 12.5,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    Expanded(
                      flex: 4,
                      child: Tooltip(
                        message: note.isEmpty ? '-' : note,
                        waitDuration: const Duration(milliseconds: 500),
                        child: Text(
                          note.isEmpty ? '-' : note,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: scheme.onSurfaceVariant),
                        ),
                      ),
                    ),
                    if (showFleet)
                      Expanded(
                        flex: 3,
                        child: Align(
                          alignment: Alignment.centerLeft,
                          child: _StatusCell(row: fleetRow),
                        ),
                      ),
                    Expanded(
                      flex: 3,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: _QuotaCell(row: fleetRow, until: until),
                      ),
                    ),
                    SizedBox(
                      width: 48,
                      child: IconButton(
                        tooltip: 'Remove ${account.label}',
                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                        onPressed: () => onRemove(account),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// `in use` / `free` / `suspended`, straight from the shared row.
class _StatusCell extends StatelessWidget {
  const _StatusCell({required this.row});

  final FleetRow? row;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final value = row;
    if (value == null) {
      return Text('-', style: TextStyle(color: scheme.onSurfaceVariant));
    }
    final (tone, icon) = switch (value.status) {
      FleetStatus.active => (StatusTone.info, Icons.lock_clock_outlined),
      FleetStatus.inactive => (
          StatusTone.success,
          Icons.check_circle_outline_rounded
        ),
      FleetStatus.suspended => (StatusTone.danger, Icons.block_rounded),
    };
    final label = value.status == FleetStatus.active && value.claimedBy.isNotEmpty
        ? '${value.status.label} · ${value.claimedBy}'
        : value.status.label;
    return StatusChip(label: label, tone: tone, icon: icon);
  }
}

/// The quota of the shared row when there is one, the local journal otherwise.
class _QuotaCell extends StatelessWidget {
  const _QuotaCell({required this.row, required this.until});

  final FleetRow? row;
  final String until;

  @override
  Widget build(BuildContext context) {
    final value = row;
    if (value != null) {
      if (!value.quotaAvailable) {
        final reset = value.resetAt;
        return StatusChip(
          label: reset == null
              ? 'no quota'
              : 'no quota until ${formatDate(reset.toLocal())}',
          tone: StatusTone.warning,
          icon: Icons.hourglass_bottom_rounded,
        );
      }
      return const StatusChip(
        label: 'yes',
        tone: StatusTone.success,
        icon: Icons.check_circle_outline_rounded,
      );
    }
    return until.isEmpty
        ? const StatusChip(label: 'ready', tone: StatusTone.success)
        : StatusChip(
            label: 'blocked until $until',
            tone: StatusTone.warning,
            icon: Icons.hourglass_bottom_rounded,
          );
  }
}
