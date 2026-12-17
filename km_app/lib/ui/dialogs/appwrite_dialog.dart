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
  late final TextEditingController _tokenField;
  late final TextEditingController _loginField;
  late final TextEditingController _noteField;

  bool _showKey = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _start = AppScope.read(context).settings.appwrite;
    _endpoint = TextEditingController(text: _start.endpoint);
    _project = TextEditingController(text: _start.projectId);
    _key = TextEditingController(text: _start.apiKey);
    _database = TextEditingController(text: _start.databaseId);
    _collection = TextEditingController(text: _start.collectionId);
    _tokenField = TextEditingController(text: _start.tokenField);
    _loginField = TextEditingController(text: _start.loginField);
    _noteField = TextEditingController(text: _start.noteField);
  }

  @override
  void dispose() {
    for (final controller in [
      _endpoint,
      _project,
      _key,
      _database,
      _collection,
      _tokenField,
      _loginField,
      _noteField,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  AppwriteConfig _config() => _start.copyWith(
        endpoint: _endpoint.text.trim(),
        projectId: _project.text.trim(),
        apiKey: _key.text.trim(),
        databaseId: _database.text.trim(),
        collectionId: _collection.text.trim(),
        tokenField: _tokenField.text.trim().isEmpty
            ? _start.tokenField
            : _tokenField.text.trim(),
        loginField: _loginField.text.trim().isEmpty
            ? _start.loginField
            : _loginField.text.trim(),
        noteField: _noteField.text.trim().isEmpty
            ? _start.noteField
            : _noteField.text.trim(),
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
                'The app reads the token documents over the REST API with the '
                'project id and an API key that has documents.read on the '
                'collection. Nothing is stored anywhere else.',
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
                        labelText: 'Collection id',
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 18),
              Text(
                'Document fields',
                style: Theme.of(context).textTheme.labelLarge?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _tokenField,
                      style: const TextStyle(fontFamily: 'Consolas'),
                      decoration: const InputDecoration(
                        labelText: 'Token attribute',
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _loginField,
                      style: const TextStyle(fontFamily: 'Consolas'),
                      decoration: const InputDecoration(
                        labelText: 'Login attribute',
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _noteField,
                      style: const TextStyle(fontFamily: 'Consolas'),
                      decoration: const InputDecoration(
                        labelText: 'Note attribute',
                      ),
                    ),
                  ),
                ],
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
