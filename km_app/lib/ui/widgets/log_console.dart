/// A selectable, auto-scrolling log console.
library;

import 'package:flutter/material.dart';

import '../../controllers/logs_controller.dart';
import '../../models/log_entry.dart';

class LogConsole extends StatefulWidget {
  const LogConsole({
    super.key,
    required this.logs,
    this.height,
    this.compact = false,
    this.emptyMessage = 'No output yet. Start a run to see the pipeline log.',
    this.tail,
  });

  final LogsController logs;
  final double? height;
  final bool compact;
  final String emptyMessage;

  /// Show only the last N entries (the dashboard tail).
  final int? tail;

  @override
  State<LogConsole> createState() => _LogConsoleState();
}

class _LogConsoleState extends State<LogConsole> {
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _keepAtBottom() {
    if (!widget.logs.autoScroll) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) {
        return;
      }
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    });
  }

  Color _color(BuildContext context, LogLevel level) {
    final scheme = Theme.of(context).colorScheme;
    return switch (level) {
      LogLevel.debug => scheme.onSurfaceVariant.withValues(alpha: 0.75),
      LogLevel.info => scheme.onSurface.withValues(alpha: 0.92),
      LogLevel.success => const Color(0xFF35C99A),
      LogLevel.warning => const Color(0xFFE2A53C),
      LogLevel.error => scheme.error,
    };
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final logs = widget.logs;

    return ListenableBuilder(
      listenable: logs,
      builder: (context, _) {
        var entries = logs.visible;
        if (widget.tail != null && entries.length > widget.tail!) {
          entries = entries.sublist(entries.length - widget.tail!);
        }
        _keepAtBottom();

        return Container(
          height: widget.height,
          width: double.infinity,
          decoration: BoxDecoration(
            color: scheme.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.7)),
          ),
          clipBehavior: Clip.antiAlias,
          child: entries.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      widget.emptyMessage,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                    ),
                  ),
                )
              : SelectionArea(
                  child: ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    itemCount: entries.length,
                    itemBuilder: (context, index) {
                      final entry = entries[index];
                      return Padding(
                        padding: EdgeInsets.only(
                          bottom: widget.compact ? 3 : 4,
                        ),
                        child: Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: '${entry.timeLabel}  ',
                                style: TextStyle(
                                  color: scheme.onSurfaceVariant
                                      .withValues(alpha: 0.55),
                                ),
                              ),
                              if ((entry.account ?? '').isNotEmpty)
                                TextSpan(
                                  text: '[${entry.account}] ',
                                  style: TextStyle(
                                    color: scheme.primary
                                        .withValues(alpha: 0.85),
                                  ),
                                ),
                              TextSpan(
                                text: entry.message,
                                style: TextStyle(
                                  color: _color(context, entry.level),
                                ),
                              ),
                            ],
                          ),
                          style: TextStyle(
                            fontFamily: 'Consolas',
                            fontSize: widget.compact ? 12.0 : 12.6,
                            height: 1.45,
                          ),
                        ),
                      );
                    },
                  ),
                ),
        );
      },
    );
  }
}
