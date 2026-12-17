/// The account list: token file or Appwrite, with search, add and remove.
library;

import 'package:flutter/material.dart';

import '../../controllers/app_controller.dart';
import '../../core/format.dart';
import '../../models/account.dart';
import '../../models/app_settings.dart';
import '../app_scope.dart';
import '../dialogs/appwrite_dialog.dart';
import '../dialogs/token_dialog.dart';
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

  Future<void> _fetch(AppController app) async {
    if (!app.settings.appwrite.isConfigured) {
      await _openAppwrite(app, fetch: true);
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
                subtitle: 'Pick the shared token file or read the tokens from '
                    'the Appwrite collection. The run always uses what is '
                    'shown below.',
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
                      ],
                      selected: {accounts.source},
                      onSelectionChanged: (value) =>
                          app.setSource(value.first),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      accounts.source == AccountSourceKind.tokenFile
                          ? app.tokenStore.file.path
                          : (app.settings.appwrite.isConfigured
                              ? '${app.settings.appwrite.normalizedEndpoint} · '
                                  'database ${app.settings.appwrite.databaseId} · '
                                  'collection ${app.settings.appwrite.collectionId}'
                              : 'The Appwrite connection is not configured yet.'),
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontFamily: 'Consolas',
                          ),
                    ),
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
                          onPressed: busy ? null : () => _openAppwrite(app),
                          icon: const Icon(Icons.settings_outlined, size: 18),
                          label: const Text('Appwrite settings'),
                        ),
                        FilledButton.icon(
                          onPressed: busy ? null : () => _fetch(app),
                          icon: const Icon(Icons.cloud_download_outlined,
                              size: 18),
                          label: Text(
                            accounts.source == AccountSourceKind.appwrite
                                ? 'Fetch from Appwrite'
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
                    '${accounts.blockedCount} out of quota.',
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
                                ? (accounts.source ==
                                        AccountSourceKind.appwrite
                                    ? 'Configure the Appwrite connection and '
                                        'press "Fetch from Appwrite", or switch '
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
    required this.onRemove,
  });

  final List<Account> rows;
  final String Function(Account account) blockedUntil;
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
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Row(
            children: [
              Expanded(flex: 3, child: Text('LOGIN', style: headerStyle)),
              Expanded(flex: 3, child: Text('KEY / PROFILE', style: headerStyle)),
              Expanded(flex: 4, child: Text('NOTE', style: headerStyle)),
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
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 9),
                child: Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: Text(
                        account.login.isEmpty ? '-' : account.login,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    Expanded(
                      flex: 3,
                      child: Text(
                        account.key,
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
                      child: Text(
                        account.note.isEmpty ? '-' : account.note,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    ),
                    Expanded(
                      flex: 3,
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: until.isEmpty
                            ? const StatusChip(
                                label: 'ready',
                                tone: StatusTone.success,
                              )
                            : StatusChip(
                                label: 'blocked until $until',
                                tone: StatusTone.warning,
                                icon: Icons.hourglass_bottom_rounded,
                              ),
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
