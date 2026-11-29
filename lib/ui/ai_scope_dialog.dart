import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../services/ai_channel.dart';

/// Explicit server IDs; shared notes are individually selected and read-only.
class AiScopeDialog extends StatefulWidget {
  const AiScopeDialog({
    super.key,
    required this.channel,
    required this.scope,
    this.transfers = false,
  });
  final AiChannel channel;
  final AiJson scope;
  final bool transfers;

  @override
  State<AiScopeDialog> createState() => _AiScopeDialogState();
}

class _AiScopeDialogState extends State<AiScopeDialog> {
  final _items = <AiJson>[];
  final _sharedItems = <AiJson>[];
  late final Set<String> _selected;
  late final Set<String> _sharedSelected;
  late bool _include;
  late bool _transfers;
  bool _loading = false, _more = true;
  String _cursor = '';
  bool _sharedLoading = false, _sharedMore = true;
  String _sharedCursor = '';
  Object? _error;
  Object? _sharedError;
  int get _count => _selected.length + _sharedSelected.length;

  @override
  void initState() {
    super.initState();
    _selected = (widget.scope['notebookIds'] as List).cast<String>().toSet();
    _sharedSelected = (widget.scope['sharedNoteIds'] as List? ?? const [])
        .cast<String>()
        .toSet();
    _include = widget.scope['includeContent'] == true;
    _transfers = widget.transfers && widget.scope['allowTransfers'] == true;
    _load();
    _loadShared();
  }

  Future<void> _loadShared() async {
    if (_sharedLoading || !_sharedMore) return;
    setState(() {
      _sharedLoading = true;
      _sharedError = null;
    });
    try {
      final page = await widget.channel.request(
        '/api2/ai/shared-notes',
        query: {'cursor': _sharedCursor},
      );
      if (!mounted) return;
      for (final value in page['Items'] as List) {
        final item = AiChannel.object(value);
        if (!_sharedItems.any((n) => n['id'] == item['id'])) {
          _sharedItems.add(item);
        }
      }
      _sharedCursor = '${page['nextCursor'] ?? ''}';
      _sharedMore = page['hasMore'] == true;
    } on Object catch (e) {
      if (mounted) _sharedError = e;
    } finally {
      if (mounted) setState(() => _sharedLoading = false);
    }
  }

  Future<void> _load() async {
    if (_loading || !_more) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await widget.channel.request(
        '/api2/ai/notebooks',
        query: {'cursor': _cursor},
      );
      if (!mounted) return;
      for (final value in page['Items'] as List) {
        final item = AiChannel.object(value);
        if (!_items.any((n) => n['id'] == item['id'])) _items.add(item);
      }
      _cursor = '${page['nextCursor'] ?? ''}';
      _more = page['hasMore'] == true;
    } on Object catch (e) {
      if (mounted) _error = e;
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(tr(context, 'aiScopeCount', [_count])),
    content: SizedBox(
      width: 420,
      height: 380,
      child: Column(
        children: [
          Text(tr(context, 'aiScopeHelp')),
          Expanded(
            child: ListView(
              children: [
                for (final item in _items)
                  CheckboxListTile(
                    value: _selected.contains(item['id']),
                    title: Text('${item['title']}'),
                    onChanged: !_selected.contains(item['id']) && _count >= 10
                        ? null
                        : (value) => setState(() {
                            if (value == true) {
                              _selected.add('${item['id']}');
                            } else {
                              _selected.remove(item['id']);
                            }
                          }),
                  ),
                if (_loading) const LinearProgressIndicator(),
                if (_error != null)
                  Text(AppStrings.of(context).errorMessage(_error!)),
                if (_more && !_loading)
                  TextButton(
                    onPressed: _load,
                    child: Text(tr(context, 'aiLoadMore')),
                  ),
                Text(tr(context, 'aiSharedNotes')),
                for (final item in _sharedItems)
                  CheckboxListTile(
                    value: _sharedSelected.contains(item['id']),
                    title: Text('${item['title']} · ${item['ownerName']}'),
                    onChanged:
                        !_sharedSelected.contains(item['id']) && _count >= 10
                        ? null
                        : (value) => setState(() {
                            if (value == true) {
                              _sharedSelected.add('${item['id']}');
                            } else {
                              _sharedSelected.remove(item['id']);
                            }
                          }),
                  ),
                if (_sharedLoading) const LinearProgressIndicator(),
                if (_sharedError != null)
                  Text(AppStrings.of(context).errorMessage(_sharedError!)),
                if (_sharedMore && !_sharedLoading)
                  TextButton(
                    onPressed: _loadShared,
                    child: Text(tr(context, 'aiMoreShared')),
                  ),
              ],
            ),
          ),
          CheckboxListTile(
            value: _include && _count > 0,
            onChanged: _count == 0
                ? null
                : (value) => setState(() => _include = value == true),
            title: Text(tr(context, 'aiScopeBodies')),
          ),
          if (widget.transfers)
            CheckboxListTile(
              value: _transfers && _selected.isNotEmpty,
              onChanged: _selected.isEmpty
                  ? null
                  : (value) => setState(() => _transfers = value == true),
              title: Text(tr(context, 'aiScopeTransfers')),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => setState(() {
          _selected.clear();
          _sharedSelected.clear();
        }),
        child: Text(tr(context, 'aiScopeClear')),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
      ),
      FilledButton(
        onPressed: () {
          final ids = _selected.toList()..sort();
          final shared = _sharedSelected.toList()..sort();
          Navigator.pop(context, <String, Object?>{
            'notebookIds': ids,
            if (shared.isNotEmpty) 'sharedNoteIds': shared,
            'includeContent': _count > 0 && _include,
            if (ids.isNotEmpty && _transfers) 'allowTransfers': true,
          });
        },
        child: Text(tr(context, 'aiConfirm')),
      ),
    ],
  );
}
