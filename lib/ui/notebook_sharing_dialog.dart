import 'package:flutter/material.dart';

import '../domain/models/notebook.dart';
import '../l10n/app_strings.dart';
import '../repositories/auth_repository.dart';

class NotebookSharingDialog extends StatefulWidget {
  const NotebookSharingDialog({
    super.key,
    required this.repository,
    required this.session,
    required this.notebook,
  });
  final AuthRepository repository;
  final StoredSession session;
  final Notebook notebook;
  @override
  State<NotebookSharingDialog> createState() => _NotebookSharingDialogState();
}

class _NotebookSharingDialogState extends State<NotebookSharingDialog> {
  final _identity = TextEditingController();
  bool _busy = false, _children = true;
  String? _error;
  List<Map<String, Object?>> _users = [];
  List<String> _suggestions = [];
  int _entryVersion = 0;
  @override
  void initState() {
    super.initState();
    _run();
  }

  @override
  void dispose() {
    _identity.dispose();
    super.dispose();
  }

  Future<void> _run([String? action, String? userId]) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final body = <String, Object?>{
        'notebookId': widget.notebook.notebookId,
        'includeChildren': _children,
      };
      if (action == 'share') {
        await widget.repository.notebookSharing(widget.session, 'share', {
          ...body,
          'identity': _identity.text.trim(),
        });
        _identity.clear();
        _entryVersion++;
      }
      if (action == 'unshare') {
        await widget.repository.notebookSharing(widget.session, 'unshare', {
          ...body,
          'toUserId': userId,
        });
      }
      final members = await widget.repository.notebookSharing(
        widget.session,
        'shareMembers',
        body,
      );
      final nav = await widget.repository.sharingNavigation(
        widget.session,
        refresh: true,
      );
      if (mounted) {
        setState(() {
          _users = (members['Users'] as List)
              .map((v) => Map<String, Object?>.from(v as Map))
              .toList();
          _suggestions = nav.suggestions.map((u) => u.username).toList();
        });
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() => _error = AppStrings.snapshot(context).errorMessage(e));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: Text('${tr(context, 'shareNotebook')} · ${widget.notebook.title}'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Autocomplete<String>(
                key: ValueKey(_entryVersion),
                optionsBuilder: (value) => _suggestions
                    .where(
                      (name) =>
                          name.toLowerCase().contains(value.text.toLowerCase()),
                    )
                    .take(20),
                onSelected: (value) => _identity.text = value,
                fieldViewBuilder: (context, controller, focus, onSubmit) =>
                    TextField(
                      controller: controller,
                      focusNode: focus,
                      enabled: !_busy,
                      onChanged: (v) => _identity.text = v,
                      decoration: InputDecoration(
                        labelText: tr(context, 'shareRecipientIdentity'),
                      ),
                    ),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(tr(context, 'includeSharedChildren')),
                value: _children,
                onChanged: _busy
                    ? null
                    : (v) => setState(() => _children = v ?? false),
              ),
              for (final user in _users)
                ListTile(
                  title: Text(user['Username'] as String),
                  trailing: IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: _busy
                        ? null
                        : () async {
                            final allowed = await showDialog<bool>(
                              context: context,
                              builder: (context) => AlertDialog(
                                title: Text(tr(context, 'manageSharing')),
                                content: Text(
                                  tr(context, 'stopNotebookSharing'),
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.pop(context, false),
                                    child: Text(tr(context, 'm0026')),
                                  ),
                                  FilledButton(
                                    onPressed: () =>
                                        Navigator.pop(context, true),
                                    child: Text(tr(context, 'm0113')),
                                  ),
                                ],
                              ),
                            );
                            if (allowed == true) {
                              await _run('unshare', user['UserId'] as String);
                            }
                          },
                  ),
                ),
              if (_busy) const LinearProgressIndicator(),
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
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
          onPressed: _busy ? null : () => _run('share'),
          child: Text(tr(context, 'manageSharing')),
        ),
      ],
    ),
  );
}
