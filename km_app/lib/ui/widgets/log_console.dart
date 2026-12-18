/// A selectable, auto-scrolling log console with a visible scrollbar.
///
/// Following the tail only holds while the view is at the bottom: scrolling up
/// to read an earlier line stops the auto-jump until the user scrolls back
/// down or presses "Latest" (or turns Follow back on in the Logs page).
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
  bool _atBottom = true;
  bool _lastFollow = true;

  @override
  void initState() {
    super.initState();
    _lastFollow = widget.logs.autoScroll;
    _scroll.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scroll.removeListener(_onScroll);
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients) {
      return;
    }
    final position = _scroll.position;
    final atBottom = position.pixels >= position.maxScrollExtent - 24;
    if (atBottom != _atBottom) {
      setState(() => _atBottom = atBottom);
    }
  }

  void _jumpToLatest() {
    if (_scroll.hasClients) {
      _scroll.jumpTo(_scroll.position.maxScrollExtent);
    }
    if (!_atBottom) {
      setState(() => _atBottom = true);
    }
  }

  void _keepAtBottom(bool follow) {
    if (follow && !_lastFollow) {
      // Follow was turned back on: snap to the end.
      _atBottom = true;
    }
    _lastFollow = follow;
    if (!follow || !_atBottom) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients) {
        return;
      }
      final position = _scroll.position;
      if ((position.maxScrollExtent - position.pixels).abs() > 0.5) {
        _scroll.jumpTo(position.maxScrollExtent);
      }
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
        _keepAtBottom(logs.autoScroll);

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
              : Stack(
                  children: [
                    Positioned.fill(
                      child: Scrollbar(
                        controller: _scroll,
                        thumbVisibility: true,
                        interactive: true,
                        thickness: 8,
                        radius: const Radius.circular(8),
                        child: SelectionArea(
                          child: ListView.builder(
                            controller: _scroll,
                            primary: false,
                            padding: const EdgeInsets.fromLTRB(14, 12, 22, 12),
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
                      ),
                    ),
                    if (!_atBottom)
                      Positioned(
                        right: 16,
                        bottom: 12,
                        child: FilledButton.tonalIcon(
                          onPressed: _jumpToLatest,
                          icon: const Icon(
                            Icons.arrow_downward_rounded,
                            size: 16,
                          ),
                          label: const Text('Latest'),
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            minimumSize: const Size(0, 34),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                        ),
                      ),
                  ],
                ),
        );
      },
    );
  }
}
