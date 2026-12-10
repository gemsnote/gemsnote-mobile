import 'package:flutter/material.dart';

import '../domain/models/note.dart';
import '../domain/models/notebook.dart';
import '../domain/models/sharing_navigation.dart';
import '../repositories/auth_repository.dart';
import '../l10n/app_strings.dart';

class SharedByMePage extends StatefulWidget {
  const SharedByMePage({
    super.key,
    required this.repository,
    required this.session,
    required this.openNote,
  });
  final AuthRepository repository;
  final StoredSession session;
  final Future<void> Function(Note) openNote;
  @override
  State<SharedByMePage> createState() => _SharedByMePageState();
}

class _SharedByMePageState extends State<SharedByMePage> {
  SharingNavigation _navigation = const SharingNavigation();
  List<Note> _notes = [];
  List<Notebook> _books = [];
  bool _loading = false;
  bool _unsharing = false;
  String? _error;
  Future<void> _unshareNotebook(
    Notebook book,
    SharingRecipient recipient,
  ) async {
    if (_unsharing) return;
    final allowed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr(context, 'revokeShare')),
        content: Text(
          tr(context, 'unshareNotebookRecipient', [
            book.title,
            recipient.username,
          ]),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr(context, 'm0026')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr(context, 'm0113')),
          ),
        ],
      ),
    );
    if (allowed != true || !mounted) return;
    setState(() => _unsharing = true);
    try {
      await widget.repository.notebookSharing(widget.session, 'unshare', {
        'notebookId': book.notebookId,
        'toUserId': recipient.userId,
        'includeChildren': true,
      });
      await _load();
    } on Object catch (error) {
      await _load();
      if (mounted) {
        setState(
          () => _error = AppStrings.snapshot(context).errorMessage(error),
        );
      }
    } finally {
      if (mounted) setState(() => _unsharing = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final cached = await widget.repository.sharingNavigation(widget.session);
      final notes = await widget.repository.notes(
        widget.session.account.cacheKey,
      );
      final books = await widget.repository.notebooks(
        widget.session.account.cacheKey,
      );
      if (!mounted) return;
      setState(() {
        _navigation = cached;
        _notes = notes.where((n) => !n.isShared).toList();
        _books = books;
      });
      final fresh = await widget.repository.sharingNavigation(
        widget.session,
        refresh: true,
      );
      if (mounted) setState(() => _navigation = fresh);
    } on Object catch (error) {
      if (mounted) {
        setState(
          () => _error = trNow(context, 'sharingRefreshFailed', [error]),
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(tr(context, 'sharedByMe')),
      actions: [
        IconButton(
          tooltip: tr(context, 'm0377'),
          onPressed: _loading ? null : _load,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: Column(
      children: [
        if (_loading) const LinearProgressIndicator(),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        Expanded(
          child: _navigation.recipients.isEmpty
              ? Center(child: Text(tr(context, 'noOutgoingShares')))
              : ListView(
                  children: [
                    for (final recipient in _navigation.recipients)
                      ExpansionTile(
                        key: ValueKey(recipient.userId),
                        title: Text(recipient.username),
                        trailing: Text('${recipient.noteIds.length}'),
                        children: [
                          for (final note in _notes.where(
                            (n) =>
                                (recipient.directNoteIds ?? recipient.noteIds)
                                    .contains(n.noteId),
                          ))
                            ListTile(
                              title: Text(note.title),
                              subtitle: Text(
                                '${note.isMarkdown ? 'MD' : 'RT'} ${note.updatedTime}',
                              ),
                              onTap: () async {
                                await widget.openNote(note);
                                if (mounted) await _load();
                              },
                            ),
                          ..._sharedBooks(recipient),
                          if (recipient.noteIds.any(
                            (id) => !_notes.any((n) => n.noteId == id),
                          ))
                            Padding(
                              padding: const EdgeInsets.all(12),
                              child: Text(tr(context, 'sharedNotesNotCached')),
                            ),
                        ],
                      ),
                  ],
                ),
        ),
      ],
    ),
  );

  List<Widget> _sharedBooks(SharingRecipient recipient) {
    final books = _books
        .where((b) => recipient.notebookIds.contains(b.notebookId))
        .toList();
    final ids = books.map((b) => b.notebookId).toSet();
    Widget branch(Notebook book, Set<String> ancestors) {
      final path = {...ancestors, book.notebookId};
      final notes = _notes
          .where(
            (n) =>
                n.notebookId == book.notebookId &&
                recipient.noteIds.contains(n.noteId),
          )
          .toList();
      return ExpansionTile(
        key: ValueKey('${recipient.userId}:${book.notebookId}'),
        leading: const Icon(Icons.folder_shared_outlined),
        title: Text(book.title),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('${notes.length}'),
            PopupMenuButton<String>(
              enabled: !_unsharing,
              onSelected: (_) => _unshareNotebook(book, recipient),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: 'unshare',
                  child: Text(tr(context, 'revokeShare')),
                ),
              ],
            ),
          ],
        ),
        children: [
          for (final child in books.where(
            (b) =>
                b.parentNotebookId == book.notebookId &&
                !path.contains(b.notebookId),
          ))
            branch(child, path),
          for (final note in notes)
            ListTile(
              title: Text(note.title),
              subtitle: Text(
                '${note.isMarkdown ? 'MD' : 'RT'} ${note.updatedTime}',
              ),
              onTap: () async {
                await widget.openNote(note);
                if (mounted) await _load();
              },
            ),
        ],
      );
    }

    return [
      for (final book in books.where(
        (b) =>
            !ids.contains(b.parentNotebookId) ||
            b.parentNotebookId == b.notebookId,
      ))
        branch(book, {}),
    ];
  }
}
