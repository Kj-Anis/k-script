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
  final List<_FallbackFields> _fallbacks = <_FallbackFields>[];

  bool _showKey = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final config = AppScope.read(context).settings.appwrite;
    _start = config;
    _endpoint = TextEditingController(text: config.endpoint);
    _project = TextEditingController(text: config.projectId);
    _key = TextEditingController(text: config.apiKey);
    _database = TextEditingController(text: config.databaseId);
    _collection = TextEditingController(text: config.collectionId);
    final chain = config.fallbackChain;
    if (chain.isEmpty) {
      _fallbacks.add(_FallbackFields());
    } else {
      for (final fallback in chain) {
        _fallbacks.add(_FallbackFields(config: fallback));
      }
    }
  }

  @override
  void dispose() {
    for (final controller in [
      _endpoint,
      _project,
      _key,
      _database,
      _collection,
    ]) {
      controller.dispose();
    }
    for (final fallback in _fallbacks) {
      fallback.dispose();
    }
    super.dispose();
  }

  AppwriteConfig? _fallbackChain() {
    AppwriteConfig? next;
    for (var index = _fallbacks.length - 1; index >= 0; index--) {
      final fields = _fallbacks[index];
      if (fields.isEmpty) {
        continue;
      }
      next = fields.toConfig(
        primaryEndpoint: _endpoint.text.trim(),
        primaryDatabase: _database.text.trim(),
        primaryCollection: _collection.text.trim(),
        next: next,
      );
    }
    return next;
  }

  AppwriteConfig _config() => _start.copyWith(
    endpoint: _endpoint.text.trim(),
    projectId: _project.text.trim(),
    apiKey: _key.text.trim(),
    databaseId: _database.text.trim(),
    collectionId: _collection.text.trim(),
    fallback: _fallbackChain(),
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

  Widget _fallbackSection(BuildContext context, int index) {
    final scheme = Theme.of(context).colorScheme;
    final fields = _fallbacks[index];
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Fallback project ${index + 1} (optional)',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              IconButton(
                tooltip: 'Remove fallback project',
                onPressed: _busy
                    ? null
                    : () => setState(() {
                        _fallbacks.removeAt(index).dispose();
                      }),
                icon: const Icon(Icons.delete_outline_rounded, size: 18),
              ),
            ],
          ),
          const SizedBox(height: 6),
          TextField(
            controller: fields.endpoint,
            decoration: const InputDecoration(
              labelText: 'Fallback endpoint (blank = primary)',
              hintText: 'https://sgp.cloud.appwrite.io/v1',
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: fields.project,
                  decoration: const InputDecoration(
                    labelText: 'Fallback project id',
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: fields.key,
                  obscureText: !fields.showKey,
                  style: const TextStyle(fontFamily: 'Consolas'),
                  decoration: InputDecoration(
                    labelText: 'Fallback API key',
                    hintText: fields.keySaved ? 'a key is saved' : 'standard_...',
                    suffixIcon: IconButton(
                      tooltip: fields.showKey ? 'Hide the key' : 'Show the key',
                      icon: Icon(
                        fields.showKey
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                      ),
                      onPressed: () =>
                          setState(() => fields.showKey = !fields.showKey),
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: fields.database,
                  decoration: const InputDecoration(
                    labelText: 'Fallback database id (blank = primary)',
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: fields.collection,
                  decoration: const InputDecoration(
                    labelText: 'Fallback table id (blank = primary)',
                  ),
                ),
              ),
            ],
          ),
          if (index < _fallbacks.length - 1)
            Divider(height: 24, color: scheme.outlineVariant),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final scheme = Theme.of(context).colorScheme;
    final keyMasked = app.settings.appwrite.apiKey.isNotEmpty;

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
                '(rows.read, rows.write). When a project hits an Appwrite '
                'limit, KM moves down the fallback list to the next cloned '
                'table. Keys are kept only in the local settings file.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 18),
              Text(
                'Primary project',
                style: Theme.of(context).textTheme.titleSmall,
              ),
              const SizedBox(height: 10),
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
              for (var index = 0; index < _fallbacks.length; index++)
                _fallbackSection(context, index),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : () => setState(() {
                          _fallbacks.add(_FallbackFields());
                        }),
                  icon: const Icon(Icons.add_rounded, size: 18),
                  label: const Text('Add fallback project'),
                ),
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

class _FallbackFields {
  _FallbackFields({AppwriteConfig? config})
    : endpoint = TextEditingController(text: config?.endpoint ?? ''),
      project = TextEditingController(text: config?.projectId ?? ''),
      key = TextEditingController(text: config?.apiKey ?? ''),
      database = TextEditingController(text: config?.databaseId ?? ''),
      collection = TextEditingController(text: config?.collectionId ?? ''),
      keySaved = config?.apiKey.trim().isNotEmpty ?? false;

  final TextEditingController endpoint;
  final TextEditingController project;
  final TextEditingController key;
  final TextEditingController database;
  final TextEditingController collection;
  final bool keySaved;
  bool showKey = false;

  bool get isEmpty =>
      endpoint.text.trim().isEmpty &&
      project.text.trim().isEmpty &&
      key.text.trim().isEmpty &&
      database.text.trim().isEmpty &&
      collection.text.trim().isEmpty;

  AppwriteConfig toConfig({
    required String primaryEndpoint,
    required String primaryDatabase,
    required String primaryCollection,
    AppwriteConfig? next,
  }) {
    return AppwriteConfig(
      endpoint: endpoint.text.trim().isEmpty
          ? primaryEndpoint
          : endpoint.text.trim(),
      projectId: project.text.trim(),
      apiKey: key.text.trim(),
      databaseId: database.text.trim().isEmpty
          ? primaryDatabase
          : database.text.trim(),
      collectionId: collection.text.trim().isEmpty
          ? primaryCollection
          : collection.text.trim(),
      fallback: next,
    );
  }

  void dispose() {
    endpoint.dispose();
    project.dispose();
    key.dispose();
    database.dispose();
    collection.dispose();
  }
}
