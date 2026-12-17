/// Add one GitHub token: verify it, then store it in the token file.
library;

import 'package:flutter/material.dart';

import '../../controllers/app_controller.dart';
import '../../models/token_check.dart';
import '../app_scope.dart';

class TokenDialog extends StatefulWidget {
  const TokenDialog({super.key});

  @override
  State<TokenDialog> createState() => _TokenDialogState();
}

class _TokenDialogState extends State<TokenDialog> {
  final TextEditingController _token = TextEditingController();
  final TextEditingController _note = TextEditingController(text: 'manual');
  bool _busy = false;
  String? _error;
  TokenCheck? _result;

  @override
  void dispose() {
    _token.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _submit(AppController app) async {
    final token = _token.text.trim();
    if (token.isEmpty) {
      setState(() => _error = 'Paste a token first.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    final check = await app.addToken(token, note: _note.text.trim());
    if (!mounted) {
      return;
    }
    setState(() {
      _busy = false;
      _result = check;
      _error = check.ok
          ? null
          : (check.error.isEmpty ? 'The token was rejected.' : check.error);
    });
  }

  String _successText(TokenCheck check) {
    final builder = StringBuffer('Verified as ${check.login}.');
    if (check.codespaces.isNotEmpty) {
      builder.write(' Codespaces: ${check.codespaces}.');
    }
    return builder.toString();
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final scheme = Theme.of(context).colorScheme;
    final done = _result?.ok == true;

    return AlertDialog(
      title: const Text('Add a GitHub token'),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              'The token is checked against GitHub, then written to '
              '${app.tokenStore.file.path}.',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.45,
                  ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _token,
              enabled: !_busy && !done,
              autofocus: true,
              style: const TextStyle(fontFamily: 'Consolas'),
              decoration: const InputDecoration(
                labelText: 'Token',
                hintText: 'ghp_... or github_pat_...',
              ),
              onSubmitted: (_) => _submit(app),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _note,
              enabled: !_busy && !done,
              decoration: const InputDecoration(
                labelText: 'Note',
                helperText: 'Free text, stored next to the token',
              ),
            ),
            if (_error != null) ...[
              const SizedBox(height: 14),
              Text(
                _error!,
                style: TextStyle(color: scheme.error, height: 1.4),
              ),
            ],
            if (done) ...[
              const SizedBox(height: 14),
              Text(
                _successText(_result!),
                style: const TextStyle(
                  color: Color(0xFF19B98A),
                  height: 1.4,
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        if (!done)
          TextButton(
            onPressed: _busy ? null : () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
        FilledButton(
          onPressed: _busy
              ? null
              : (done
                  ? () => Navigator.of(context).pop()
                  : () => _submit(app)),
          child: _busy
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Text(done ? 'Done' : 'Check & add'),
        ),
      ],
    );
  }
}
