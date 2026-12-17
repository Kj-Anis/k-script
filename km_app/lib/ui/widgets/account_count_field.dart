/// The account-count input: a number field with step buttons.
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class AccountCountField extends StatefulWidget {
  const AccountCountField({
    super.key,
    required this.value,
    required this.onChanged,
    this.max = 999,
    this.enabled = true,
  });

  final int value;
  final int max;
  final bool enabled;
  final ValueChanged<int> onChanged;

  @override
  State<AccountCountField> createState() => _AccountCountFieldState();
}

class _AccountCountFieldState extends State<AccountCountField> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.value == 0 ? '0' : '${widget.value}');
  final FocusNode _focus = FocusNode();

  @override
  void didUpdateWidget(covariant AccountCountField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_focus.hasFocus && widget.value != oldWidget.value) {
      _controller.text = '${widget.value}';
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _set(int value) {
    final next = value.clamp(0, widget.max);
    _controller.text = '$next';
    widget.onChanged(next);
  }

  void _applyText() {
    final parsed = int.tryParse(_controller.text.trim());
    _set(parsed ?? 0);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          onPressed:
              widget.enabled && widget.value > 0 ? () => _set(widget.value - 1) : null,
          tooltip: 'One account fewer',
          icon: const Icon(Icons.remove_rounded),
          style: IconButton.styleFrom(
            backgroundColor: scheme.surfaceContainer,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: scheme.outlineVariant),
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 96,
          child: TextField(
            controller: _controller,
            focusNode: _focus,
            enabled: widget.enabled,
            textAlign: TextAlign.center,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _applyText(),
            onTapOutside: (_) => _applyText(),
            onEditingComplete: _applyText,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
            decoration: const InputDecoration(
              isDense: true,
              contentPadding: EdgeInsets.symmetric(vertical: 12),
              helperText: null,
            ),
          ),
        ),
        const SizedBox(width: 8),
        IconButton(
          onPressed: widget.enabled && widget.value < widget.max
              ? () => _set(widget.value + 1)
              : null,
          tooltip: 'One account more',
          icon: const Icon(Icons.add_rounded),
          style: IconButton.styleFrom(
            backgroundColor: scheme.surfaceContainer,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: BorderSide(color: scheme.outlineVariant),
            ),
          ),
        ),
      ],
    );
  }
}
