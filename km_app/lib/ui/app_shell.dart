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
    final accounts = app.accounts.eligible;
    final error = await app.run.start(
      mode: _mode,
      accounts: accounts,
      config: app.settings.config,
      ghPath: app.resolvedGhPath,
    );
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
    final scheme = Theme.of(context).colorScheme;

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
              VerticalDivider(
                width: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.7),
              ),
              Expanded(
                child: Column(
                  children: [
                    _TopBar(
                      title: _titleFor(_index),
                      index: _index,
                      app: app,
                      onToggleTheme: () => _toggleTheme(app),
                      onSettings: () => setState(() => _index = 4),
                    ),
                    Divider(
                      height: 1,
                      color: scheme.outlineVariant.withValues(alpha: 0.7),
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

    return NavigationRail(
      extended: MediaQuery.sizeOf(context).width >= 1180,
      backgroundColor: scheme.surfaceContainerLow,
      selectedIndex: index,
      onDestinationSelected: onChanged,
      labelType: MediaQuery.sizeOf(context).width >= 1180
          ? NavigationRailLabelType.none
          : NavigationRailLabelType.all,
      leading: Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [Color(0xFF4F7CFF), Color(0xFF23D3A2)],
                ),
                borderRadius: BorderRadius.circular(12),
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
          ],
        ),
      ),
      trailing: Expanded(
        child: Column(
          children: [
            const Spacer(),
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: IconButton(
                tooltip: busy ? 'Stop the run (Esc)' : 'Run (F5)',
                onPressed: busy ? onStop : onRun,
                icon: Icon(
                  busy ? Icons.stop_circle_outlined : Icons.play_circle_outline,
                ),
                color: busy ? scheme.error : scheme.primary,
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Text(
                busy ? 'stop' : 'run',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
              ),
            ),
          ],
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
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.title,
    required this.index,
    required this.app,
    required this.onToggleTheme,
    required this.onSettings,
  });

  final String title;
  final int index;
  final AppController app;
  final VoidCallback onToggleTheme;
  final VoidCallback onSettings;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final run = app.run;
    final busy = run.isRunning;

    return Container(
      height: 64,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      color: scheme.surfaceContainerLow,
      child: Row(
        children: [
          Text(
            title,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                  letterSpacing: -0.2,
                ),
          ),
          const SizedBox(width: 14),
          if (busy)
            Text(
              '${run.mode.label} · ${run.status.label.toLowerCase()}',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
            ),
          const Spacer(),
          if (busy)
            TextButton.icon(
              onPressed: () => app.run.stop(),
              icon: const Icon(Icons.stop_rounded, size: 18),
              label: const Text('Stop'),
              style: TextButton.styleFrom(foregroundColor: scheme.error),
            ),
          IconButton(
            tooltip: 'Toggle the theme',
            onPressed: onToggleTheme,
            icon: Icon(
              app.settings.theme == AppThemeMode.dark
                  ? Icons.light_mode_outlined
                  : Icons.dark_mode_outlined,
            ),
          ),
          IconButton(
            tooltip: 'Settings (Ctrl+,)',
            onPressed: onSettings,
            icon: const Icon(Icons.settings_outlined),
          ),
        ],
      ),
    );
  }
}
