/// Edit the direct Turso connection. Values are saved on their own so a fetch
/// on the accounts page always uses what is on screen.
library;

import 'package:flutter/material.dart';

import '../../controllers/app_controller.dart';
import '../../models/turso_config.dart';
import '../app_scope.dart';

class TursoDialog extends StatefulWidget {
  const TursoDialog({super.key, this.onSaved});

  final Future<void> Function()? onSaved;

  @override
  State<TursoDialog> createState() => _TursoDialogState();
}

class _TursoDialogState extends State<TursoDialog> {
  late final TextEditingController _url;
  late final TextEditingController _token;
  bool _showToken = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final config = AppScope.read(context).settings.turso;
    _url = TextEditingController(text: config.databaseUrl);
    _token = TextEditingController(text: config.authToken);
  }

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _save(AppController app, {bool fetch = false}) async {
    final config = TursoConfig(
      databaseUrl: _url.text.trim(),
      authToken: _token.text.trim(),
    );
    final problems = config.validate();
    if (problems.isNotEmpty) {
      setState(() => _error = problems.first);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    await app.setTurso(config);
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

    return AlertDialog(
      title: const Text('Turso connection'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Direct libSQL/Turso connection. Reads, claims, releases and '
                'the 70-minute auto-release go straight to Turso; no Appwrite '
                'function or custom endpoint is needed.',
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _url,
                style: const TextStyle(fontFamily: 'Consolas'),
                decoration: const InputDecoration(
                  labelText: 'Database URL',
                  hintText:
                      'libsql://km-fleet-org.aws-ap-southeast-1.turso.io',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _token,
                obscureText: !_showToken,
                style: const TextStyle(fontFamily: 'Consolas'),
                decoration: InputDecoration(
                  labelText: 'Auth token',
                  hintText: _token.text.trim().isEmpty
                      ? 'Turso database token'
                      : 'a token is saved',
                  suffixIcon: IconButton(
                    tooltip: _showToken ? 'Hide the token' : 'Show the token',
                    icon: Icon(
                      _showToken
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                    ),
                    onPressed: () => setState(() => _showToken = !_showToken),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                'The token is stored in settings.json, like the Appwrite key. '
                'Every PC using this database needs the same URL and token.',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.4,
                    ),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                Text(
                  _error!,
                  style: TextStyle(color: scheme.error, fontWeight: FontWeight.w600),
                ),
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
          onPressed: _busy ? null : () => _save(app, fetch: true),
          child: const Text('Save & fetch'),
        ),
        FilledButton(
          onPressed: _busy ? null : () => _save(app),
          child: const Text('Save'),
        ),
      ],
    );
  }
}
