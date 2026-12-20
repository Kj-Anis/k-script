/// Edit the Appwrite connection. The values are saved on their own, so the
/// fetch on the accounts page always uses what is on screen.
library;

import 'package:flutter/material.dart';

import '../../controllers/app_controller.dart';
import '../../models/appwrite_config.dart';
import '../app_scope.dart';

class AppwriteDialog extends StatefulWidget {
  const AppwriteDialog({super.key, this.onSaved});

  /// Called after the settings are persisted (e.g. to fetch straight away).
  final Future<void> Function()? onSaved;

  @override
  State<AppwriteDialog> createState() => _AppwriteDialogState();
}

class _AppwriteDialogState extends State<AppwriteDialog> {
  late AppwriteConfig _start;
  late final TextEditingController _endpoint;
  late final TextEditingController _project;
  late final TextEditingController _key;
  late final TextEditingController _database;
  late final TextEditingController _collection;
  late final TextEditingController _fallbackEndpoint;
  late final TextEditingController _fallbackProject;
  late final TextEditingController _fallbackKey;
  late final TextEditingController _fallbackDatabase;
  late final TextEditingController _fallbackCollection;

  bool _showKey = false;
  bool _showFallbackKey = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final config = AppScope.read(context).settings.appwrite;
    _start = config;
    final backup = config.fallback;
    _endpoint = TextEditingController(text: config.endpoint);
    _project = TextEditingController(text: config.projectId);
    _key = TextEditingController(text: config.apiKey);
    _database = TextEditingController(text: config.databaseId);
    _collection = TextEditingController(text: config.collectionId);
    _fallbackEndpoint = TextEditingController(text: backup?.endpoint ?? '');
    _fallbackProject = TextEditingController(text: backup?.projectId ?? '');
    _fallbackKey = TextEditingController(text: backup?.apiKey ?? '');
    _fallbackDatabase = TextEditingController(text: backup?.databaseId ?? '');
    _fallbackCollection = TextEditingController(
      text: backup?.collectionId ?? '',
    );
  }

  @override
  void dispose() {
    for (final controller in [
      _endpoint,
      _project,
      _key,
      _database,
      _collection,
      _fallbackEndpoint,
      _fallbackProject,
      _fallbackKey,
      _fallbackDatabase,
      _fallbackCollection,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  AppwriteConfig? _fallback() {
    final allEmpty =
        _fallbackEndpoint.text.trim().isEmpty &&
        _fallbackProject.text.trim().isEmpty &&
        _fallbackKey.text.trim().isEmpty &&
        _fallbackDatabase.text.trim().isEmpty &&
        _fallbackCollection.text.trim().isEmpty;
    if (allEmpty) {
      return null;
    }
    return AppwriteConfig(
      endpoint: _fallbackEndpoint.text.trim().isEmpty
          ? _endpoint.text.trim()
          : _fallbackEndpoint.text.trim(),
      projectId: _fallbackProject.text.trim(),
      apiKey: _fallbackKey.text.trim(),
      databaseId: _fallbackDatabase.text.trim().isEmpty
          ? _database.text.trim()
          : _fallbackDatabase.text.trim(),
      collectionId: _fallbackCollection.text.trim().isEmpty
          ? _collection.text.trim()
          : _fallbackCollection.text.trim(),
    );
  }

  AppwriteConfig _config() => _start.copyWith(
        endpoint: _endpoint.text.trim(),
        projectId: _project.text.trim(),
        apiKey: _key.text.trim(),
        databaseId: _database.text.trim(),
        collectionId: _collection.text.trim(),
        fallback: _fallback(),
      );

  Future<void> _save(AppController app, {bool fetch = false}) async {
    final config = _config();
    final problems = config.validate();
    if (problems.isNotEmpty) {
      setState(() => _error = problems.first);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    await app.setAppwrite(config);
    if (fetch) {
      await app.fetchAppwrite();
    }
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    await widget.onSaved?.call();
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final scheme = Theme.of(context).colorScheme;
    final keyMasked = app.settings.appwrite.apiKey.isNotEmpty;
    final fallbackKeyMasked =
        app.settings.appwrite.fallback?.apiKey.isNotEmpty ?? false;

    return AlertDialog(
      title: const Text('Appwrite connection'),
      content: SizedBox(
        width: 620,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'KM reads and updates the fleet table over the REST API with '
                'the project id and an API key that can read and write rows '
                '(rows.read, rows.write). When the primary project hits an '
                'Appwrite limit, KM switches to the fallback clone. Keys are '
                'kept only in the local settings file.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.45,
                    ),
              ),
              const SizedBox(height: 18),
              TextField(
                controller: _endpoint,
                decoration: const InputDecoration(
                  labelText: 'Endpoint',
                  hintText: 'https://cloud.appwrite.io/v1',
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _project,
                      decoration: const InputDecoration(
                        labelText: 'Project id',
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _key,
                      obscureText: !_showKey,
                      style: const TextStyle(fontFamily: 'Consolas'),
                      decoration: InputDecoration(
                        labelText: 'API key',
                        hintText: keyMasked ? 'a key is saved' : 'standard_...',
                        suffixIcon: IconButton(
                          tooltip: _showKey ? 'Hide the key' : 'Show the key',
                          icon: Icon(
                            _showKey
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                          ),
                          onPressed: () =>
                              setState(() => _showKey = !_showKey),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _database,
                      decoration: const InputDecoration(
                        labelText: 'Database id',
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _collection,
                      decoration: const InputDecoration(
                        labelText: 'Table id',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 20),
              Text(
                'Fallback project (optional — used on Appwrite limits)',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _fallbackEndpoint,
                decoration: const InputDecoration(
                  labelText: 'Fallback endpoint (blank = primary)',
                  hintText: 'https://sgp.cloud.appwrite.io/v1',
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _fallbackProject,
                      decoration: const InputDecoration(
                        labelText: 'Fallback project id',
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _fallbackKey,
                      obscureText: !_showFallbackKey,
                      style: const TextStyle(fontFamily: 'Consolas'),
                      decoration: InputDecoration(
                        labelText: 'Fallback API key',
                        hintText: fallbackKeyMasked
                            ? 'a key is saved'
                            : 'standard_...',
                        suffixIcon: IconButton(
                          tooltip: _showFallbackKey
                              ? 'Hide the key'
                              : 'Show the key',
                          icon: Icon(
                            _showFallbackKey
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                          ),
                          onPressed: () => setState(
                            () => _showFallbackKey = !_showFallbackKey,
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _fallbackDatabase,
                      decoration: const InputDecoration(
                        labelText: 'Fallback database id (blank = primary)',
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _fallbackCollection,
                      decoration: const InputDecoration(
                        labelText: 'Fallback table id (blank = primary)',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              Text(
                'The table columns (login, token, status, quota, resetAt, '
                'claimedBy, claimedAt, lastRunAt, lastResult) are fixed; KM '
                'reads and writes them by name.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.4,
                    ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 14),
                Text(_error!, style: TextStyle(color: scheme.error)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        OutlinedButton(
          onPressed: _busy ? null : () => _save(app),
          child: const Text('Save'),
        ),
        FilledButton(
          onPressed: _busy ? null : () => _save(app, fetch: true),
          child: _busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Save & fetch'),
        ),
      ],
    );
  }
}
