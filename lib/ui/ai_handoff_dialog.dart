import 'dart:math';

import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../services/ai_channel.dart';

/// Only public conversation text and explicit user edits are carried over.
/// This dialog never calls a model and never infers or widens an API scope.
class AiHandoffDialog extends StatefulWidget {
  const AiHandoffDialog({
    super.key,
    required this.draft,
    required this.target,
    required this.confirm,
  });
  final AiJson draft;
  final String target;
  final Future<AiJson> Function(String text, String requestId) confirm;
  @override
  State<AiHandoffDialog> createState() => _AiHandoffDialogState();
}

class _AiHandoffDialogState extends State<AiHandoffDialog> {
  late final TextEditingController _text;
  bool _busy = false;
  Object? _error;
  String _attempt = '', _attemptText = '';
  @override
  void initState() {
    super.initState();
    _text = TextEditingController(
      text: '${widget.draft['previousSummary'] ?? ''}',
    );
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || _text.text.trim().isEmpty || _text.text.runes.length > 8000) {
      return;
    }
    if (_attempt.isEmpty || _attemptText != _text.text) {
      _attemptText = _text.text;
      final random = Random.secure();
      _attempt = List.generate(
        12,
        (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await widget.confirm(_text.text, _attempt);
      if (mounted) Navigator.pop(context, result);
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: Text(tr(context, 'aiHandoffTitle')),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 600),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(widget.target),
              Text(tr(context, 'aiHandoffHelp')),
              ExpansionTile(
                title: Text(tr(context, 'aiHandoffReview')),
                children: [
                  if ('${widget.draft['previousSummary'] ?? ''}'.isNotEmpty)
                    SelectableText('${widget.draft['previousSummary']}'),
                  for (final item
                      in (widget.draft['messages'] as List? ?? const []).map(
                        AiChannel.object,
                      ))
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: SelectableText(
                        '${item['role'] == 'user' ? tr(context, 'aiHandoffMe') : tr(context, 'aiTitle')}: ${item['content']}',
                      ),
                    ),
                ],
              ),
              if (widget.draft['includeContent'] == true)
                Text(tr(context, 'aiHandoffBodyHelp')),
              TextField(
                controller: _text,
                enabled: !_busy,
                minLines: 4,
                maxLines: 8,
                maxLength: 8000,
                buildCounter: (
                  context, {
                  required currentLength,
                  required isFocused,
                  required maxLength,
                }) => Text("${_text.text.runes.length} / 8000"),
                decoration: InputDecoration(
                  labelText: tr(context, 'aiHandoffSummary'),
                ),
                onChanged: (_) => setState(() {}),
              ),
              if (_error != null)
                Text(
                  AppStrings.of(context).errorMessage(_error!),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              if (_busy) const LinearProgressIndicator(),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: Text(tr(context, 'm0026')),
        ),
        FilledButton(
          onPressed: _busy || _text.text.trim().isEmpty ? null : _submit,
          child: Text(tr(context, 'aiHandoffConfirm')),
        ),
      ],
    ),
  );
}
