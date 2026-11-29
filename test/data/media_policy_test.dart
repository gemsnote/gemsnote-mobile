import 'package:flutter_test/flutter_test.dart';
import 'package:gemsnote/data/database/app_database.dart';
import 'package:gemsnote/domain/models/account.dart';
import 'package:gemsnote/domain/models/note.dart';
import 'package:gemsnote/domain/models/notebook.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test(
    'media policy survives offline edits, cache writes, and stale responses',
    () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final db = await AppDatabase.open(databasePath: inMemoryDatabasePath);
      addTearDown(db.raw.close);
      final account = Account(
        userId: 'u',
        server: Uri.parse('https://notes.example'),
        username: 'u',
        email: '',
        logo: '',
      );
      final book = Notebook(
        notebookId: 'b',
        parentNotebookId: '',
        title: 'b',
        sequence: 0,
        usn: 1,
        numberNotes: 1,
        isDeleted: false,
      );
      final n = Note.fromJson({
        'NoteId': 'n',
        'NotebookId': 'b',
        'UserId': 'u',
        'Title': 'source',
        'Content': 'body',
        'Usn': 2,
        'IsMarkdown': true,
        'BlockExternalMedia': true,
      });
      await db.replaceSnapshot(
        account: account,
        notebooks: [book],
        notes: [n],
        tags: [],
        lastSyncUsn: 2,
      );
      expect(
        (await db.cachedNote(account.cacheKey, 'n'))!.blockExternalMedia,
        isTrue,
      );
      await db.mergeChanges(
        account: account,
        notebooks: [],
        notes: [
          n.copyWith(content: 'remote', usn: 3, blockExternalMedia: false),
        ],
        tags: [],
        lastSyncUsn: 3,
      );
      expect(
        (await db.cachedNote(account.cacheKey, 'n'))!.blockExternalMedia,
        isTrue,
      );
      await db.saveLocalNote(
        account.cacheKey,
        n.copyWith(title: 'edit', blockExternalMedia: false),
      );
      expect(
        (await db.cachedNote(account.cacheKey, 'n'))!.blockExternalMedia,
        isTrue,
      );
      expect(
        (await db.dirtyNotes(account.cacheKey)).single.blockExternalMedia,
        isTrue,
      );
      final clone = n.copyWith(noteId: 'copy');
      expect(clone.blockExternalMedia, isTrue);
      expect(
        Note.fromJson({'BlockExternalMedia': true})
            .copyWith(title: 'x')
            .blockExternalMedia,
        isTrue,
      );
    },
  );
}
