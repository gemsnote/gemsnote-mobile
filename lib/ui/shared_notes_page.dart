import '../l10n/app_strings.dart';

import 'package:flutter/material.dart';

import '../domain/models/shared_note.dart';
import '../domain/models/shared_file.dart';
import '../domain/models/note_image_reference.dart';
import '../repositories/auth_repository.dart';
import 'note_reader_page.dart';
import 'shared_files_page.dart';
import 'shared_note_destination_dialog.dart';
import 'shared_copy_confirmation.dart';
import '../domain/models/sharing_navigation.dart';
import 'notebook_target_picker.dart';
import '../core/api/api2_client.dart' show newNotebookCopyTaskId;
import '../core/async/cancellation.dart';

class SharedNotesPage extends StatefulWidget {
  const SharedNotesPage({
    super.key,
    required this.repository,
    required this.session,
    this.initialNoteId,
    this.initialCachedOnly = false,
    this.embedded = false,
  });
  final AuthRepository repository;
  final StoredSession session;
  final String? initialNoteId;
  final bool initialCachedOnly;
  final bool embedded;
  @override
  State<SharedNotesPage> createState() => _SharedNotesPageState();
}

class _SharedNotesPageState extends State<SharedNotesPage> {
  List<SharedNote> _notes = [];
  SharingNavigation _navigation = const SharingNavigation();
  bool _loading = false;
  bool _organizing = false;
  final _copyJobs = <String, Map<String, Object?>>{};
  String? _copyingNotebook;
  int _copied = 0, _copyTotal = 0;
  Cancellation? _copyCancellation;
  bool _copyCancelling = false;
  final _cancelledCopyJobs = <String>{};
  String? _opening;
  String? _error;
  bool _cachedOnly = false;
  int _generation = 0;
  bool _initialOpened = false;

  Future<void> _moveOrCopy(
    SharedNote note, {
    BuildContext? readerContext,
  }) async {
    if (_organizing) return;
    _organizing = true;
    try {
      final books = (await widget.repository.notebooks(
        widget.session.account.cacheKey,
      )).where((b) => !b.isDeleted).toList();
      if (!mounted || (readerContext != null && !readerContext.mounted)) return;
      final choice = await showDialog<SharedNoteDestination>(
        context: readerContext ?? context,
        builder: (_) => SharedNoteDestinationDialog(notebooks: books),
      );
      if (choice == null) return;
      setState(() => _opening = note.note.noteId);
      final policy = await confirmSharedCopy(
        readerContext ?? context,
        widget.repository,
        widget.session,
        note.note.userId,
        note.note.noteId,
        'note',
      );
      if (policy == null) return;
      await widget.repository.copySharedNote(
        widget.session,
        note,
        choice.notebookId,
        policy: policy,
      );
      if (readerContext != null && readerContext.mounted) {
        Navigator.pop(readerContext);
      }
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(trNow(context, 'm0665'))));
      }
    } on Object catch (error) {
      if (readerContext != null && readerContext.mounted) {
        ScaffoldMessenger.of(readerContext).showSnackBar(
          SnackBar(
            content: Text(
              AppStrings.snapshot(readerContext).errorMessage(error),
            ),
          ),
        );
      } else if (mounted) {
        setState(
          () => _error = AppStrings.snapshot(context).errorMessage(error),
        );
      }
    } finally {
      _organizing = false;
      if (mounted) {
        setState(
          () => _opening = readerContext?.mounted == true
              ? note.note.noteId
              : null,
        );
      }
    }
  }

  @override
  void initState() {
    super.initState();
    _cachedOnly = widget.initialCachedOnly;
    _load();
  }

  Future<void> _load() async {
    if (_opening != null) return;
    final generation = ++_generation;
    setState(() {
      _loading = true;
      _error = null;
      _notes = [];
    });
    try {
      final notes = await widget.repository.sharedNotes(
        widget.session,
        cachedOnly: _cachedOnly,
      );
      final navigation = await widget.repository.sharingNavigation(
        widget.session,
      );
      if (mounted && generation == _generation) {
        setState(() {
          _notes = notes;
          _navigation = navigation;
        });
        final initial = widget.initialNoteId;
        final target = initial == null
            ? null
            : notes.where((item) => item.note.noteId == initial).firstOrNull;
        if (!_initialOpened && initial != null) {
          _initialOpened = true;
          if (target == null) {
            setState(() => _error = trNow(context, 'deepLinkMissing'));
          } else {
            await _open(target);
          }
        }
      }
    } on Object catch (error) {
      if (mounted && generation == _generation) {
        setState(() => _error = trNow(context, 'm0373', [error]));
      }
    } finally {
      if (mounted && generation == _generation) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _open(SharedNote note) async {
    if (_opening != null) return;
    setState(() {
      _opening = note.note.noteId;
      _error = null;
    });
    try {
      final content = await widget.repository.sharedContent(
        widget.session,
        note,
        cachedOnly: _cachedOnly,
      );
      if (!mounted) return;
      SharedFile? image(Uri uri) {
        final id = cachedImageFileId(uri, widget.session.account.server);
        return note.files
            .where((file) => file.fileId == id && !file.isAttachment)
            .firstOrNull;
      }

      await Navigator.push(
        context,
        MaterialPageRoute<void>(
          builder: (readerContext) => NoteReaderPage(
            sharedBy:
                _navigation.owners
                    .where((u) => u.userId == note.note.userId)
                    .firstOrNull
                    ?.username ??
                note.note.userId,
            onSharedOrganize: () =>
                _moveOrCopy(note, readerContext: readerContext),
            note: content,
            externalImages: _cachedOnly || !content.blockExternalMedia
                ? null
                : widget.repository.externalImageAccess(
                    widget.session,
                    content,
                  ),
            readOnly: true,
            safeHtmlPreview: true,
            loadCachedImage: (uri) async {
              final file = image(uri);
              return file == null
                  ? null
                  : widget.repository.cachedSharedFile(
                      widget.session,
                      note,
                      file,
                    );
            },
            canDownloadImage: (uri) =>
                !_cachedOnly &&
                image(uri) != null &&
                image(uri)!.size <= image(uri)!.maxBytes,
            downloadImage: _cachedOnly
                ? null
                : (uri) {
                    final file = image(uri);
                    if (file == null) {
                      return Future.error(StateError(trNow(context, 'm0374')));
                    }
                    return widget.repository.downloadSharedFile(
                      widget.session,
                      note,
                      file,
                    );
                  },
            onFiles: () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => SharedFilesPage(
                  repository: widget.repository,
                  session: widget.session,
                  note: note,
                  cachedOnly: _cachedOnly,
                ),
              ),
            ),
          ),
        ),
      );
    } on Object catch (error) {
      if (mounted) setState(() => _error = trNow(context, 'm0375', [error]));
    } finally {
      if (mounted) setState(() => _opening = null);
    }
  }

  Future<void> _copyNotebook(Map<String, Object?> book) async {
    if (_organizing) return;
    _organizing = true;
    try {
      final id = book['NotebookId'] as String;
      if (_copyJobs.containsKey(id)) {
        await _runCopyNotebook(id);
        return;
      }
      final books = await widget.repository.notebooks(
        widget.session.account.cacheKey,
      );
      if (!mounted) return;
      String? destination;
      final picked = await showDialog<bool>(
        context: context,
        builder: (context) => StatefulBuilder(
          builder: (context, setState) => AlertDialog(
            title: Text(tr(context, 'sharedCopyNotebook')),
            content: SizedBox(
              width: 420,
              height: 340,
              child: NotebookTargetPicker(
                notebooks: books,
                allowRoot: true,
                selected: destination,
                onSelected: (id) => setState(() => destination = id),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: Text(tr(context, 'm0026')),
              ),
              FilledButton(
                onPressed: destination == null
                    ? null
                    : () => Navigator.pop(context, true),
                child: Text(tr(context, 'm0664')),
              ),
            ],
          ),
        ),
      );
      if (picked != true || !mounted) return;
      final owner = book['OwnerUserId'] as String;
      final policy = await confirmSharedCopy(
        context,
        widget.repository,
        widget.session,
        owner,
        id,
        'notebook',
      );
      if (policy == null) return;
      _copyJobs[id] = {
        'copyId': newNotebookCopyTaskId(),
        'notebookId': id,
        'ownerId': owner,
        'parentNotebookId': destination,
        'includeChildren': true,
        ...policy,
      };
      await _runCopyNotebook(id);
    } on Object catch (error) {
      if (mounted) {
        setState(
          () => _error = AppStrings.snapshot(context).errorMessage(error),
        );
      }
    } finally {
      _organizing = false;
      if (mounted) setState(() => _copyingNotebook = null);
    }
  }

  Future<void> _runCopyNotebook(String id) async {
    if (_cancelledCopyJobs.contains(id)) {
      final resumed = await widget.repository.notebookSharing(
        widget.session,
        'resumeCopy',
        {'copyId': _copyJobs[id]!['copyId']},
      );
      if (resumed['RestartRequired'] == true) {
        _copyJobs[id]!['copyId'] = newNotebookCopyTaskId();
      }
      _cancelledCopyJobs.remove(id);
    }
    final cancellation = Cancellation();
    _copyCancellation = cancellation;
    if (mounted) {
      setState(() {
        _copyingNotebook = id;
        _error = null;
      });
    }
    final result = await widget.repository.notebookSharing(
      widget.session,
      'copyShared',
      _copyJobs[id]!,
      cancellation: cancellation,
      onProgress: (copied, total) {
        if (mounted) {
          setState(() {
            _copied = copied;
            _copyTotal = total;
          });
        }
      },
    );
    if (result['Cancelled'] == true) {
      _cancelledCopyJobs.add(id);
    } else {
      _copyJobs.remove(id);
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            trNow(
              context,
              result['Cancelled'] == true ? 'notebookCopyCancelled' : 'm0665',
            ),
          ),
        ),
      );
    }
  }

  Future<void> _cancelCopy() async {
    final id = _copyingNotebook;
    if (id == null || _copyCancelling) return;
    _copyCancellation?.cancel();
    setState(() => _copyCancelling = true);
    try {
      final result = await widget.repository.cancelNotebookCopy(
        widget.session,
        _copyJobs[id]!['copyId'] as String,
      );
      if (result['Cancelled'] == true) _cancelledCopyJobs.add(id);
      if (mounted) {
        setState(() {
          _copied = result['CopiedNotes'] as int;
          _copyTotal = result['TotalNotes'] as int;
        });
      }
    } on Object catch (error) {
      if (mounted) {
        setState(
          () => _error = AppStrings.snapshot(context).errorMessage(error),
        );
      }
    } finally {
      if (mounted) setState(() => _copyCancelling = false);
    }
  }

  @override
  void dispose() {
    _copyCancellation?.cancel();
    super.dispose();
  }

  Widget _sharedTile(SharedNote shared) => ListTile(
    title: Text(
      shared.note.title.isEmpty ? tr(context, 'm0275') : shared.note.title,
    ),
    subtitle: Text(
      '${shared.note.isMarkdown ? 'MD' : 'RT'} ${shared.note.updatedTime}',
    ),
    trailing: _opening == shared.note.noteId
        ? const SizedBox.square(
            dimension: 20,
            child: CircularProgressIndicator(),
          )
        : IconButton(
            tooltip: tr(context, 'copySharedToMine'),
            icon: const Icon(Icons.copy_outlined),
            onPressed: _opening == null ? () => _moveOrCopy(shared) : null,
          ),
    onTap: _opening == null ? () => _open(shared) : null,
  );

  List<Widget> _sharingTree() {
    final owners = {
      for (final owner in _navigation.owners) owner.userId: owner.username,
    };
    for (final note in _notes) {
      owners.putIfAbsent(note.note.userId, () => note.note.userId);
    }
    for (final book in _navigation.sharedNotebooks) {
      final id = book['OwnerUserId'] as String;
      owners.putIfAbsent(id, () => id);
    }
    return [
      for (final owner in owners.entries)
        Builder(
          builder: (context) {
            final books = _navigation.sharedNotebooks
                .where((b) => b['OwnerUserId'] == owner.key)
                .toList();
            final ids = books.map((b) => b['NotebookId']).toSet();
            Widget branch(Map<String, Object?> book, Set<Object?> ancestors) {
              final id = book['NotebookId'];
              final path = {...ancestors, id};
              return ExpansionTile(
                key: ValueKey('shared-book:$id'),
                leading: const Icon(Icons.folder_shared_outlined),
                title: Text(book['Title'] as String),
                trailing: IconButton(
                  tooltip: tr(context, 'sharedCopyNotebook'),
                  icon: const Icon(Icons.copy_outlined),
                  onPressed: _organizing ? null : () => _copyNotebook(book),
                ),
                children: [
                  for (final child in books.where(
                    (b) =>
                        b['ParentNotebookId'] == id &&
                        !path.contains(b['NotebookId']),
                  ))
                    branch(child, path),
                  for (final note in _notes.where(
                    (n) =>
                        n.note.userId == owner.key && n.note.notebookId == id,
                  ))
                    _sharedTile(note),
                ],
              );
            }

            return ExpansionTile(
              key: ValueKey('shared-owner:${owner.key}'),
              initiallyExpanded: true,
              title: Text(owner.value),
              trailing: Text(
                '${_notes.where((n) => n.note.userId == owner.key).length}',
              ),
              children: [
                for (final book in books.where(
                  (b) =>
                      !ids.contains(b['ParentNotebookId']) ||
                      b['ParentNotebookId'] == b['NotebookId'],
                ))
                  branch(book, {}),
                for (final note in _notes.where(
                  (n) =>
                      n.note.userId == owner.key &&
                      !ids.contains(n.note.notebookId),
                ))
                  _sharedTile(note),
              ],
            );
          },
        ),
    ];
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      automaticallyImplyLeading: !widget.embedded,
      title: Text(tr(context, 'm0376')),
      actions: [
        IconButton(
          tooltip: tr(context, 'm0377'),
          onPressed: _loading || _opening != null ? null : _load,
          icon: const Icon(Icons.refresh),
        ),
      ],
    ),
    body: Column(
      children: [
        SwitchListTile(
          title: Text(tr(context, 'm0226')),
          subtitle: Text(tr(context, 'm0378')),
          value: _cachedOnly,
          onChanged: _opening != null
              ? null
              : (value) {
                  setState(() => _cachedOnly = value);
                  _load();
                },
        ),
        Padding(padding: EdgeInsets.all(12), child: Text(tr(context, 'm0379'))),
        if (_loading) const LinearProgressIndicator(),
        if (_copyingNotebook != null) ...[
          Text(
            tr(
              context,
              _copyCancelling
                  ? 'notebookCopyCancelling'
                  : _cancelledCopyJobs.contains(_copyingNotebook)
                  ? 'notebookCopyCancelledProgress'
                  : 'notebookCopyProgress',
              [_copied, _copyTotal],
            ),
          ),
          LinearProgressIndicator(
            value: _copyTotal == 0 ? null : _copied / _copyTotal,
          ),
          TextButton(
            onPressed:
                _copyCancelling || _cancelledCopyJobs.contains(_copyingNotebook)
                ? null
                : _cancelCopy,
            child: Text(
              tr(
                context,
                _copyCancelling
                    ? 'notebookCopyCancellingAction'
                    : 'notebookCopyCancelAction',
              ),
            ),
          ),
        ],
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              trMessage(context, _error!),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        Expanded(
          child: !_loading && _notes.isEmpty
              ? Center(
                  child: Text(
                    _error == null
                        ? (_cachedOnly
                              ? tr(context, 'm0380')
                              : tr(context, 'm0381'))
                        : tr(context, 'm0236'),
                  ),
                )
              : ListView(children: _sharingTree()),
        ),
      ],
    ),
  );
}
