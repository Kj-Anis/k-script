/// The window: navigation rail, keyboard shortcuts and the run controls that
/// the dashboard and the shortcuts share.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../controllers/app_controller.dart';
import '../models/app_settings.dart';
import '../models/run_mode.dart';
import 'app_scope.dart';
import 'theme.dart';
import 'views/accounts_view.dart';
import 'views/dashboard_view.dart';
import 'views/logs_view.dart';
import 'views/quota_view.dart';
import 'views/settings_view.dart';
import 'widgets/status_chip.dart';

class KmApp extends StatelessWidget {
  const KmApp({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);

    return MaterialApp(
      title: 'KM',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.build(AppThemeMode.light, Brightness.light),
      darkTheme: AppTheme.build(AppThemeMode.dark, Brightness.dark),
      themeMode: switch (app.settings.theme) {
        AppThemeMode.system => ThemeMode.system,
        AppThemeMode.light => ThemeMode.light,
        AppThemeMode.dark => ThemeMode.dark,
      },
      home: const AppShell(),
    );
  }
}

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int _index = 0;
  RunMode _mode = RunMode.deploy;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final app = AppScope.read(context);
      if (!app.initialized) {
        app.initialize();
      }
    });
  }

  Future<void> _start(AppController app) async {
    final error = await app.startRun(_mode);
    if (error != null && mounted) {
      final scheme = Theme.of(context).colorScheme;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(error),
        backgroundColor: scheme.error,
      ));
    }
  }

  void _stop(AppController app) {
    app.run.stop();
  }

  void _toggleTheme(AppController app) {
    final next = app.settings.theme == AppThemeMode.dark
        ? AppThemeMode.light
        : AppThemeMode.dark;
    app.setTheme(next);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);

    if (!app.initialized) {
      return const Scaffold(
        body: Center(
          child: SizedBox(
            width: 160,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text('Loading settings and the token file ...'),
              ],
            ),
          ),
        ),
      );
    }

    if (app.startupError != null) {
      return Scaffold(
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Card(
              margin: const EdgeInsets.all(24),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'The app could not start',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                    ),
                    const SizedBox(height: 10),
                    Text(app.startupError!),
                    const SizedBox(height: 20),
                    FilledButton.icon(
                      onPressed: () {
                        app
                          ..startupError = null
                          ..initialized = false;
                        app.initialize();
                      },
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Try again'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    final pages = [
      DashboardView(
        mode: _mode,
        onModeChanged: (value) => setState(() => _mode = value),
        onRun: () => _start(app),
        onStop: () => _stop(app),
        onOpenLogs: () => setState(() => _index = 3),
      ),
      const AccountsView(),
      const QuotaView(),
      const LogsView(),
      const SettingsView(),
    ];

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.digit1, control: true): () =>
            setState(() => _index = 0),
        const SingleActivator(LogicalKeyboardKey.digit2, control: true): () =>
            setState(() => _index = 1),
        const SingleActivator(LogicalKeyboardKey.digit3, control: true): () =>
            setState(() => _index = 2),
        const SingleActivator(LogicalKeyboardKey.digit4, control: true): () =>
            setState(() => _index = 3),
        const SingleActivator(LogicalKeyboardKey.digit5, control: true): () =>
            setState(() => _index = 4),
        const SingleActivator(LogicalKeyboardKey.f5): () => _start(app),
        const SingleActivator(LogicalKeyboardKey.escape): () => _stop(app),
        const SingleActivator(LogicalKeyboardKey.comma, control: true): () =>
            setState(() => _index = 4),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: Row(
            children: [
              _Rail(
                index: _index,
                onChanged: (value) => setState(() => _index = value),
                onRun: () => _start(app),
                onStop: () => _stop(app),
                app: app,
              ),
              Expanded(
                child: Column(
                  children: [
                    _TopBar(
                      title: _titleFor(_index),
                      subtitle: _subtitleFor(app),
                      app: app,
                      onToggleTheme: () => _toggleTheme(app),
                      onSettings: () => setState(() => _index = 4),
                    ),
                    Expanded(
                      child: IndexedStack(index: _index, children: pages),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _titleFor(int index) => switch (index) {
        0 => 'Dashboard',
        1 => 'Accounts',
        2 => 'Quota',
        3 => 'Logs',
        _ => 'Settings',
      };

  String _subtitleFor(AppController app) => switch (_index) {
        0 => '${app.settings.source == AccountSourceKind.appwrite ? 'Appwrite fleet' : 'Token file'}'
            ' · claiming as ${app.machineName}',
        1 => '${app.accounts.active.length} loaded · '
            '${app.accounts.fleet.ready.length} ready to claim',
        2 => 'Quota journal and the monthly reset',
        3 => 'Pipeline output from the current session',
        _ => 'Connection, fleet identity and pipeline defaults',
      };
}

class _Rail extends StatelessWidget {
  const _Rail({
    required this.index,
    required this.onChanged,
    required this.onRun,
    required this.onStop,
    required this.app,
  });

  final int index;
  final ValueChanged<int> onChanged;
  final VoidCallback onRun;
  final VoidCallback onStop;
  final AppController app;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final busy = app.run.isRunning;
    final extended = MediaQuery.sizeOf(context).width >= 1180;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(
          right: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        ),
      ),
      child: NavigationRail(
        extended: extended,
        minExtendedWidth: 236,
        selectedIndex: index,
        onDestinationSelected: onChanged,
        labelType: extended
            ? NavigationRailLabelType.none
            : NavigationRailLabelType.all,
        leading: Padding(
          padding: EdgeInsets.fromLTRB(
            extended ? 20 : 8,
            18,
            extended ? 20 : 8,
            10,
          ),
          child: SizedBox(
            width: extended ? 196 : 48,
            child: Row(
              mainAxisAlignment:
                  extended ? MainAxisAlignment.start : MainAxisAlignment.center,
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFF4F7CFF), Color(0xFF23D3A2)],
                    ),
                    borderRadius: BorderRadius.circular(13),
                    boxShadow: [
                      BoxShadow(
                        color: const Color(0xFF4F7CFF).withValues(alpha: 0.35),
                        blurRadius: 14,
                        offset: const Offset(0, 5),
                      ),
                    ],
                  ),
                  child: const Center(
                    child: Text(
                      'KM',
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                        letterSpacing: 0.5,
                      ),
                    ),
                  ),
                ),
                if (extended) ...[
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'KM Codespaces',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.2,
                              ),
                        ),
                        Text(
                          'Fleet console',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                                letterSpacing: 0.3,
                              ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        trailing: Expanded(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              extended ? 18 : 10,
              0,
              extended ? 18 : 10,
              18,
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (extended)
                  SizedBox(
                    width: 200,
                    child: busy
                        ? OutlinedButton.icon(
                            onPressed: onStop,
                            icon: const Icon(Icons.stop_rounded, size: 18),
                            label: const Text('Stop run'),
                            style: OutlinedButton.styleFrom(
                              foregroundColor: scheme.error,
                              side: BorderSide(
                                color: scheme.error.withValues(alpha: 0.5),
                              ),
                              padding: const EdgeInsets.symmetric(vertical: 14),
                            ),
                          )
                        : FilledButton.icon(
                            onPressed: onRun,
                            icon: const Icon(Icons.play_arrow_rounded, size: 18),
                            label: const Text('Run fleet'),
                            style: FilledButton.styleFrom(
                              padding: const EdgeInsets.symmetric(vertical: 14),
                            ),
                          ),
                  )
                else
                  busy
                      ? IconButton.filledTonal(
                          tooltip: 'Stop the run (Esc)',
                          onPressed: onStop,
                          color: scheme.error,
                          icon: const Icon(Icons.stop_rounded),
                        )
                      : IconButton.filled(
                          tooltip: 'Run (F5)',
                          onPressed: onRun,
                          icon: const Icon(Icons.play_arrow_rounded),
                        ),
              ],
            ),
          ),
        ),
        destinations: const [
          NavigationRailDestination(
            icon: Icon(Icons.dashboard_outlined),
            selectedIcon: Icon(Icons.dashboard_rounded),
            label: Text('Dashboard'),
          ),
          NavigationRailDestination(
            icon: Icon(Icons.people_outline_rounded),
            selectedIcon: Icon(Icons.people_rounded),
            label: Text('Accounts'),
          ),
          NavigationRailDestination(
            icon: Icon(Icons.hourglass_bottom_outlined),
            selectedIcon: Icon(Icons.hourglass_bottom_rounded),
            label: Text('Quota'),
          ),
          NavigationRailDestination(
            icon: Icon(Icons.terminal_outlined),
            selectedIcon: Icon(Icons.terminal_rounded),
            label: Text('Logs'),
          ),
          NavigationRailDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings_rounded),
            label: Text('Settings'),
          ),
        ],
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.title,
    required this.subtitle,
    required this.app,
    required this.onToggleTheme,
    required this.onSettings,
  });

  final String title;
  final String subtitle;
  final AppController app;
  final VoidCallback onToggleTheme;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final run = app.run;
    final busy = run.isRunning;

    return Container(
      height: 68,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(
          bottom: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.6)),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.2,
                      ),
                ),
                const SizedBox(height: 1),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          if (app.settings.liveUpdates) ...[
            StatusChip(
              label: app.liveConnected ? 'live' : 'offline',
              tone: app.liveConnected ? StatusTone.success : StatusTone.warning,
              icon: app.liveConnected
                  ? Icons.bolt_rounded
                  : Icons.bolt_outlined,
            ),
            const SizedBox(width: 10),
          ],
          if (busy) ...[
            StatusChip(
              label: '${run.mode.label} ${run.progress.label}',
              tone: StatusTone.info,
              icon: Icons.play_arrow_rounded,
            ),
            const SizedBox(width: 6),
            TextButton.icon(
              onPressed: () => app.run.stop(),
              icon: const Icon(Icons.stop_rounded, size: 18),
              label: const Text('Stop'),
              style: TextButton.styleFrom(foregroundColor: scheme.error),
            ),
          ],
          IconButton(
            tooltip: 'Toggle the theme',
            onPressed: onToggleTheme,
            style: IconButton.styleFrom(
              backgroundColor: scheme.surfaceContainer,
              side: BorderSide(
                color: scheme.outlineVariant.withValues(alpha: 0.6),
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: Icon(
              app.settings.theme == AppThemeMode.dark
                  ? Icons.light_mode_outlined
                  : Icons.dark_mode_outlined,
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            tooltip: 'Settings (Ctrl+,)',
            onPressed: onSettings,
            style: IconButton.styleFrom(
              backgroundColor: scheme.surfaceContainer,
              side: BorderSide(
                color: scheme.outlineVariant.withValues(alpha: 0.6),
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
    );
  }
}
