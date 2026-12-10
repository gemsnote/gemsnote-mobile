import 'package:flutter/material.dart';

import '../repositories/auth_repository.dart';
import '../domain/models/note.dart';
import '../domain/models/notebook.dart';
import '../l10n/app_strings.dart';
import 'notebook_target_picker.dart';

class NotebookTrashPage extends StatefulWidget {
  const NotebookTrashPage({
    super.key,
    required this.repository,
    required this.session,
    required this.openNote,
  });
  final AuthRepository repository;
  final StoredSession session;
  final Future<void> Function(Note) openNote;
  @override
  State<NotebookTrashPage> createState() => _NotebookTrashPageState();
}

class _NotebookTrashPageState extends State<NotebookTrashPage> {
  List<Notebook> _books = [];
  List<Note> _notes = [];
  Notebook? _current;
  bool _busy = false;
  String? _error;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final books = await widget.repository.trashNotebooks(
        widget.session.account.cacheKey,
      );
      final notes = await widget.repository.noteSummaries(
        widget.session.account.cacheKey,
        notebookId: _current?.notebookId,
        trashOnly: true,
      );
      if (mounted) {
        setState(() {
          _books = books;
          _notes = notes;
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

  Future<void> _emptyTrash() async {
    if (_busy) return;
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr(context, 'emptyTrash')),
        content: Text(tr(context, 'emptyTrashConfirm')),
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
    if (yes != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.repository.emptyTrash(widget.session);
      if (!mounted) return;
      _current = null;
      await _load();
    } on Object catch (e) {
      if (mounted) {
        setState(() => _error = AppStrings.snapshot(context).errorMessage(e));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _changeNote(Note note, bool purge) async {
    if (_busy) return;
    try {
      if (purge) {
        final yes = await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(note.title),
            content: Text(tr(context, 'trashNotePurgeConfirm')),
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
        if (yes != true || !mounted) return;
        setState(() => _busy = true);
        await widget.repository.deleteTrash(widget.session, note.noteId);
        await widget.repository.synchronize(widget.session);
      } else {
        final books = await widget.repository.notebooks(
          widget.session.account.cacheKey,
        );
        if (!mounted) return;
        String? target = books.any((b) => b.notebookId == note.notebookId)
            ? note.notebookId
            : null;
        target ??= await showDialog<String>(
          context: context,
          builder: (context) => StatefulBuilder(
            builder: (context, update) => AlertDialog(
              title: Text(tr(context, 'trashNoteRestore')),
              content: SizedBox(
                width: 320,
                height: 320,
                child: NotebookTargetPicker(
                  notebooks: books,
                  selected: target,
                  onSelected: (id) => update(() => target = id),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: Text(tr(context, 'm0026')),
                ),
                FilledButton(
                  onPressed: target == null
                      ? null
                      : () => Navigator.pop(context, target),
                  child: Text(tr(context, 'm0113')),
                ),
              ],
            ),
          ),
        );

        if (target == null || !mounted) return;
        setState(() => _busy = true);
        await widget.repository.restoreTrashNote(widget.session, note, target!);
      }
      if (mounted) await _load();
    } on Object catch (e) {
      if (mounted) {
        setState(() => _error = AppStrings.snapshot(context).errorMessage(e));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _change(Notebook book, bool purge) async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          tr(context, purge ? 'trashNotebookPurge' : 'trashNotebookRestore'),
        ),
        content: Text(
          tr(
            context,
            purge ? 'trashNotebookPurgeConfirm' : 'trashNotebookRestoreConfirm',
            [book.title],
          ),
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
    if (yes != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.repository.changeTrashedNotebook(
        widget.session,
        book,
        purge: purge,
      );
      if (!mounted) return;
      if (_current?.notebookId == book.notebookId) _current = null;
      await _load();
    } on Object catch (e) {
      if (mounted) {
        setState(() => _error = AppStrings.snapshot(context).errorMessage(e));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ids = _books.map((b) => b.notebookId).toSet();
    final children = _books
        .where(
          (b) => _current == null
              ? !ids.contains(b.parentNotebookId)
              : b.parentNotebookId == _current!.notebookId,
        )
        .toList();
    return Scaffold(
      appBar: AppBar(
        title: Text(_current?.title ?? tr(context, 'm0520')),
        leading: _current == null
            ? null
            : IconButton(
                icon: const Icon(Icons.arrow_back),
                onPressed: _busy
                    ? null
                    : () {
                        setState(() => _current = null);
                        _load();
                      },
              ),
        actions: [
          IconButton(
            tooltip: tr(context, 'emptyTrash'),
            icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: _busy ? null : _emptyTrash,
          ),
          if (_current != null)
            PopupMenuButton<bool>(
              key: const ValueKey('trash-notebook-actions'),
              enabled: !_busy,
              onSelected: (p) => _change(_current!, p),
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: false,
                  child: Text(tr(context, 'trashNotebookRestore')),
                ),
                PopupMenuItem(
                  value: true,
                  child: Text(tr(context, 'trashNotebookPurge')),
                ),
              ],
            ),
        ],
      ),
      body: Column(
        children: [
          if (_busy) const LinearProgressIndicator(),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          Expanded(
            child: ListView(
              children: [
                for (final book in children)
                  ListTile(
                    leading: const Icon(Icons.folder_outlined),
                    title: Text(book.title),
                    subtitle: Text('${book.numberNotes}'),
                    onTap: _busy
                        ? null
                        : () {
                            setState(() => _current = book);
                            _load();
                          },
                    trailing: PopupMenuButton<bool>(
                      enabled: !_busy,
                      onSelected: (p) => _change(book, p),
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: false,
                          child: Text(tr(context, 'trashNotebookRestore')),
                        ),
                        PopupMenuItem(
                          value: true,
                          child: Text(tr(context, 'trashNotebookPurge')),
                        ),
                      ],
                    ),
                  ),
                for (final note in _notes)
                  ListTile(
                    leading: const Icon(Icons.article_outlined),
                    title: Text(note.title),
                    trailing: PopupMenuButton<bool>(
                      enabled: !_busy,
                      onSelected: (p) => _changeNote(note, p),
                      itemBuilder: (_) => [
                        PopupMenuItem(
                          value: false,
                          child: Text(tr(context, 'trashNoteRestore')),
                        ),
                        PopupMenuItem(
                          value: true,
                          child: Text(tr(context, 'trashNotebookPurge')),
                        ),
                      ],
                    ),
                    onTap: _busy
                        ? null
                        : () async {
                            await showDialog<void>(
                              context: context,
                              builder: (context) => AlertDialog(
                                title: Text(note.title),
                                content: Text(tr(context, 'trashMetadataOnly')),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(context),
                                    child: Text(tr(context, 'm0026')),
                                  ),
                                ],
                              ),
                            );
                          },
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
