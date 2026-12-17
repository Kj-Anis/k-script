/// The full console: filter, copy, save and clear.
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../controllers/app_controller.dart';
import '../../core/clock.dart';
import '../../core/paths.dart';
import '../../models/log_entry.dart';
import '../app_scope.dart';
import '../widgets/log_console.dart';
import '../widgets/panel.dart';
import '../widgets/status_chip.dart';

class LogsView extends StatefulWidget {
  const LogsView({super.key});

  @override
  State<LogsView> createState() => _LogsViewState();
}

class _LogsViewState extends State<LogsView> {
  final TextEditingController _search = TextEditingController();

  @override
  void initState() {
    super.initState();
    _search.text = AppScope.read(context).logs.query;
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _snack(BuildContext context, String message, {bool error = false}) {
    final scheme = Theme.of(context).colorScheme;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        backgroundColor: error ? scheme.error : null,
      ),
    );
  }

  Future<void> _save(AppController app) async {
    final stamp = formatStamp(app.clock.nowUtc())
        .replaceAll(':', '')
        .replaceAll('-', '')
        .replaceAll(' ', '-');
    final file = File(joinPath(app.resolvedStateDir, 'km-run-$stamp.log'));
    final saved = await app.logs.saveTo(file);
    if (!mounted) {
      return;
    }
    if (saved == null) {
      _snack(context, 'Could not save the log to ${file.path}', error: true);
    } else {
      _snack(context, 'Saved ${file.path}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final logs = app.logs;

    return ListenableBuilder(
      listenable: logs,
      builder: (context, _) {
        final scheme = Theme.of(context).colorScheme;

        return Padding(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
          child: Panel(
            title: 'Console',
            subtitle:
                'Everything the run printed, newest at the bottom. '
                '${logs.entries.length} line(s) kept.',
            trailing: StatusChip(
              label: logs.autoScroll ? 'following' : 'paused',
              tone: logs.autoScroll ? StatusTone.success : StatusTone.neutral,
              icon: logs.autoScroll
                  ? Icons.vertical_align_bottom_rounded
                  : Icons.pause_rounded,
            ),
            child: Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 10,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SizedBox(
                        width: 300,
                        child: TextField(
                          controller: _search,
                          onChanged: logs.setQuery,
                          decoration: InputDecoration(
                            isDense: true,
                            hintText: 'Filter the log',
                            prefixIcon: const Icon(
                              Icons.search_rounded,
                              size: 20,
                            ),
                            suffixIcon: logs.query.isEmpty
                                ? null
                                : IconButton(
                                    tooltip: 'Clear the filter',
                                    icon: const Icon(
                                      Icons.close_rounded,
                                      size: 18,
                                    ),
                                    onPressed: () {
                                      _search.clear();
                                      logs.setQuery('');
                                    },
                                  ),
                          ),
                        ),
                      ),
                      SizedBox(
                        width: 168,
                        child: DropdownButtonFormField<LogLevel?>(
                          initialValue: logs.minimumLevel,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Minimum level',
                            isDense: true,
                          ),
                          items: const [
                            DropdownMenuItem(
                              value: null,
                              child: Text(
                                'Everything',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            DropdownMenuItem(
                              value: LogLevel.info,
                              child: Text(
                                'Info',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            DropdownMenuItem(
                              value: LogLevel.success,
                              child: Text(
                                'Ok',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            DropdownMenuItem(
                              value: LogLevel.warning,
                              child: Text(
                                'Warnings',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            DropdownMenuItem(
                              value: LogLevel.error,
                              child: Text(
                                'Errors',
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                          onChanged: logs.setMinimumLevel,
                        ),
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Switch(
                            value: logs.autoScroll,
                            onChanged: logs.setAutoScroll,
                          ),
                          const SizedBox(width: 6),
                          const Text('Follow'),
                        ],
                      ),
                      OutlinedButton.icon(
                        onPressed: logs.isEmpty
                            ? null
                            : () async {
                                final messenger = ScaffoldMessenger.of(
                                  this.context,
                                );
                                await Clipboard.setData(
                                  ClipboardData(text: logs.text),
                                );
                                if (mounted) {
                                  messenger.showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        'Copied ${logs.entries.length} line(s) '
                                        'to the clipboard.',
                                      ),
                                    ),
                                  );
                                }
                              },
                        icon: const Icon(Icons.copy_all_outlined, size: 18),
                        label: const Text('Copy'),
                      ),
                      OutlinedButton.icon(
                        onPressed: logs.isEmpty ? null : () => _save(app),
                        icon: const Icon(Icons.save_alt_rounded, size: 18),
                        label: const Text('Save'),
                      ),
                      TextButton.icon(
                        onPressed: logs.isEmpty ? null : logs.clear,
                        icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                        label: const Text('Clear'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Expanded(
                    child: LogConsole(
                      logs: logs,
                      emptyMessage:
                          'The console is empty. Start a run or a '
                          'quota scan; the log streams here as it happens.',
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    logs.query.isEmpty && logs.minimumLevel == null
                        ? 'Showing every line.'
                        : '${logs.visible.length} of ${logs.entries.length} '
                              'line(s) match the filter.',
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
