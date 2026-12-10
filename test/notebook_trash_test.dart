import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gemsnote/data/database/app_database.dart';
import 'package:gemsnote/domain/models/account.dart';
import 'package:gemsnote/domain/models/note.dart';
import 'package:gemsnote/domain/models/notebook.dart';
import 'package:gemsnote/repositories/auth_repository.dart';
import 'package:gemsnote/ui/notebook_trash_page.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final account = Account(
  userId: 'u',
  server: Uri.parse('https://example.test'),
  username: 'u',
  email: '',
  logo: '',
);
final books = [
  Notebook.fromJson({'NotebookId': 'root', 'Title': 'Folder', 'IsTrash': true}),
  Notebook.fromJson({
    'NotebookId': 'child',
    'ParentNotebookId': 'root',
    'Title': 'Child',
    'IsTrash': true,
  }),
];
final note = Note.fromJson({
  'NoteId': 'n',
  'NotebookId': 'child',
  'UserId': 'u',
  'Title': 'Archived note',
  'Content': 'keep body',
  'IsTrash': true,
});

class TrashRepository implements AuthRepository {
  bool restored = false;
  int changes = 0;
  int emptyCalls = 0;
  bool failEmpty = false;
  @override
  Future<void> emptyTrash(StoredSession session) async {
    emptyCalls++;
    if (failEmpty) throw StateError("offline");
    restored = true;
  }

  @override
  Future<List<Notebook>> trashNotebooks(String accountId) async =>
      restored ? [] : books;
  @override
  Future<List<Note>> noteSummaries(
    String accountId, {
    String? notebookId,
    bool starredOnly = false,
    bool trashOnly = false,
  }) async => notebookId == 'child' ? [note] : [];
  @override
  Future<void> changeTrashedNotebook(
    StoredSession session,
    Notebook notebook, {
    bool purge = false,
  }) async {
    changes++;
    expect(purge, false);
    expect(notebook.notebookId, 'child');
    restored = true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  test('offline snapshot retains archived notebook hierarchy and original note membership', () async {
    final database = await AppDatabase.open(databasePath: inMemoryDatabasePath);
    addTearDown(database.raw.close);
    await database.replaceSnapshot(
      account: account,
      notebooks: books,
      notes: [note],
      tags: [],
      lastSyncUsn: 4,
    );
    expect(await database.notebooks(account.cacheKey), isEmpty);
    final trash = await database.notebooks(account.cacheKey, trash: true);
    expect(trash.length, 2);
    expect(
      trash.singleWhere((b) => b.notebookId == 'child').parentNotebookId,
      'root',
    );
    expect(trash.singleWhere((b) => b.notebookId == 'child').numberNotes, 1);
    expect(await database.notes(account.cacheKey, trashOnly: true), isEmpty);
    final content = (await database.notes(
      account.cacheKey,
      notebookId: 'child',
      trashOnly: true,
    )).single;
    expect(content.content, '');
    expect(content.contentLoaded, false);
    expect(content.notebookId, 'child');
    await database.cacheNotebook(
      account.cacheKey,
      Notebook.fromJson({'NotebookId': 'root', 'Title': 'Folder', 'Usn': 5}),
    );
    await database.cacheNotebook(
      account.cacheKey,
      Notebook.fromJson({
        'NotebookId': 'child',
        'ParentNotebookId': 'root',
        'Title': 'Child',
        'Usn': 6,
      }),
    );
    expect((await database.notebooks(account.cacheKey)).length, 2);
  });
  testWidgets(
    'empty trash requires confirmation and preserves the list on failure',
    (tester) async {
      tester.view.physicalSize = const Size(600, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repo = TrashRepository();
      await tester.pumpWidget(
        MaterialApp(
          home: NotebookTrashPage(
            repository: repo,
            session: StoredSession(account: account, token: 'fixture'),
            openNote: (_) async {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('清空回收站'));
      await tester.pumpAndSettle();
      expect(find.textContaining('所有笔记本和笔记'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(repo.emptyCalls, 0);
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      expect(find.text('Folder'), findsOneWidget);
      await tester.tapAt(const Offset(550, 300));
      await tester.pumpAndSettle();
      repo.failEmpty = true;
      await tester.tap(find.byTooltip('清空回收站'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '确定'));
      await tester.pumpAndSettle();
      expect(repo.emptyCalls, 1);
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      expect(find.text('Folder'), findsOneWidget);
      await tester.tapAt(const Offset(550, 300));
      await tester.pumpAndSettle();
      repo.failEmpty = false;
      await tester.tap(find.byTooltip('清空回收站'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '确定'));
      await tester.pumpAndSettle();
      expect(repo.emptyCalls, 2);
      expect(find.text('Folder'), findsNothing);
    },
  );
  testWidgets('wide trash keeps notebook hierarchy outside the note list', (
    tester,
  ) async {
    final repo = TrashRepository();
    await tester.pumpWidget(
      MaterialApp(
        home: NotebookTrashPage(
          repository: repo,
          session: StoredSession(account: account, token: 'fixture'),
          openNote: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Drawer), findsNothing);
    expect(find.text('Folder'), findsOneWidget);
    expect(find.text('Child'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('trash-book-root')));
    await tester.pumpAndSettle();
    expect(find.text('Child'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('trash-book-child')));
    await tester.pumpAndSettle();
    final notes = find.byKey(const ValueKey('trash-note-list'));
    expect(
      find.descendant(of: notes, matching: find.text('Archived note')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: notes, matching: find.text('Folder')),
      findsNothing,
    );
    expect(
      find.descendant(of: notes, matching: find.text('Child')),
      findsNothing,
    );
    await tester.tap(find.byKey(const ValueKey('trash-book-root')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('trash-book-child')), findsNothing);
  });
  testWidgets(
    'trash opens notebooks as a tree and confirms restoring a whole notebook',
    (tester) async {
      tester.view.physicalSize = const Size(600, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repo = TrashRepository();
      String? opened;
      await tester.pumpWidget(
        MaterialApp(
          home: NotebookTrashPage(
            repository: repo,
            session: StoredSession(account: account, token: 'fixture'),
            openNote: (n) async {
              opened = n.noteId;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      expect(find.text('Folder'), findsOneWidget);
      await tester.tapAt(const Offset(550, 300));
      await tester.pumpAndSettle();
      expect(find.text('Archived note'), findsNothing);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('trash-note-list')),
          matching: find.byIcon(Icons.folder_outlined),
        ),
        findsNothing,
      );
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Folder'));
      await tester.pumpAndSettle();
      expect(find.text('Child'), findsNothing);
      await tester.tap(find.byTooltip('Open navigation menu'));
      await tester.pumpAndSettle();
      expect(find.text('Child'), findsOneWidget);
      await tester.tap(find.text('Child'));
      await tester.pumpAndSettle();
      expect(find.text('Archived note'), findsOneWidget);
      await tester.tap(find.text('Archived note'));
      await tester.pumpAndSettle();
      expect(opened, isNull);
      expect(find.textContaining('正文保存在服务端'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('trash-notebook-actions')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复笔记本'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '取消'));
      await tester.pumpAndSettle();
      expect(repo.changes, 0);
      await tester.tap(find.byKey(const ValueKey('trash-notebook-actions')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复笔记本'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '确定'));
      await tester.pumpAndSettle();
      expect(repo.changes, 1);
      expect(find.text('Archived note'), findsNothing);
    },
  );
}
