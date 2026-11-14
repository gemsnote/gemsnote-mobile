import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:gemsnote/core/api/api2_client.dart';
import 'package:gemsnote/data/database/app_database.dart';
import 'package:gemsnote/domain/models/account.dart';
import 'package:gemsnote/domain/models/note.dart';
import 'package:gemsnote/domain/models/notebook.dart';
import 'package:gemsnote/repositories/auth_repository.dart';
import 'package:gemsnote/sync/sync_coordinator.dart';

import 'data/cached_login_test.dart' show MemorySessions;

void main() {
  test(
    'large notebook summaries omit bodies and metadata edits preserve them',
    () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final db = await AppDatabase.open(databasePath: inMemoryDatabasePath);
      addTearDown(db.raw.close);
      final account = Account(
        userId: 'u',
        server: Uri.parse('https://example.test'),
        username: 'u',
        email: '',
        logo: '',
      );
      final body = 'large body ' * 1000;
      await db.replaceSnapshot(
        account: account,
        notebooks: [
          Notebook.fromJson({'NotebookId': 'b', 'Title': 'Book', 'Usn': 1}),
        ],
        notes: List.generate(
          1001,
          (i) => Note.fromJson({
            'NoteId': 'n$i',
            'NotebookId': 'b',
            'UserId': 'u',
            'Title': 'Title $i',
            'Content': body,
            'Usn': i + 2,
          }),
        ),
        tags: [],
        lastSyncUsn: 1002,
      );
      final api = Api2Client();
      final repo = AuthRepository(
        api,
        db,
        MemorySessions(),
        SyncCoordinator(api, db),
      );
      final rows = await repo.noteSummaries(account.cacheKey, notebookId: 'b');
      expect(rows, hasLength(1001));
      expect(rows.every((n) => n.content.isEmpty && !n.contentLoaded), isTrue);
      final note = rows.first;
      expect((await repo.noteForReading(account.cacheKey, note)).content, body);
      await expectLater(
        db.saveLocalNote(account.cacheKey, note),
        throwsStateError,
      );
      await repo.saveNote(
        StoredSession(account: account, token: 'test'),
        note.copyWith(title: 'Changed'),
      );
      final saved = await db.cachedNote(account.cacheKey, note.noteId);
      expect(saved!.title, 'Changed');
      expect(saved.content, body);
      expect(saved.contentLoaded, isTrue);
      await db.raw.update(
        'notes',
        {'is_trash': 1},
        where: 'account_id=? AND server_id=?',
        whereArgs: [account.cacheKey, note.noteId],
      );
      final trash = (await repo.noteSummaries(
        account.cacheKey,
        trashOnly: true,
      )).single;
      expect(
        (await repo.noteForReading(account.cacheKey, trash)).content,
        body,
      );
    },
  );
  test(
    'notebook order is account scoped and rejects mixed parents atomically',
    () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final db = await AppDatabase.open(databasePath: inMemoryDatabasePath);
      addTearDown(db.raw.close);
      final account = Account(
        userId: 'u',
        server: Uri.parse('https://example.test'),
        username: 'u',
        email: '',
        logo: '',
      );
      await db.replaceSnapshot(
        account: account,
        notebooks: [
          Notebook.fromJson({'NotebookId': 'a', 'Title': 'A'}),
          Notebook.fromJson({'NotebookId': 'z', 'Title': 'Z'}),
          Notebook.fromJson({
            'NotebookId': 'child',
            'ParentNotebookId': 'a',
            'Title': 'Child',
          }),
        ],
        notes: [],
        tags: [],
        lastSyncUsn: 1,
      );
      await db.reorderNotebooks(account.cacheKey, ['z', 'a']);
      expect(
        (await db.notebooks(account.cacheKey))
            .firstWhere((n) => n.notebookId == 'a')
            .sequence,
        1,
      );
      await expectLater(
        db.reorderNotebooks(account.cacheKey, ['a', 'child']),
        throwsStateError,
      );
      await expectLater(
        db.reorderNotebooks(account.cacheKey, ['a', 'a']),
        throwsStateError,
      );
      await expectLater(db.reorderNotebooks('other', ['a']), throwsStateError);
      expect(
        (await db.notebooks(account.cacheKey))
            .firstWhere((n) => n.notebookId == 'a')
            .sequence,
        1,
      );
    },
  );
}
