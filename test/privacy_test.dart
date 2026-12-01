import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:gemsnote/core/api/api2_client.dart';
import 'package:gemsnote/data/database/app_database.dart';
import 'package:gemsnote/domain/models/account.dart';
import 'package:gemsnote/domain/models/note.dart';
import 'package:gemsnote/domain/models/notebook.dart';
import 'package:gemsnote/domain/models/notebook_tree.dart';
import 'package:gemsnote/services/ai_client_harness.dart';
import 'package:gemsnote/ui/note_reader_page.dart';

void main() {
  const id = '507f1f77bcf86cd799439011';
  final note = Note.fromJson({
    'NoteId': id,
    'NotebookId': 'child',
    'UserId': 'owner',
    'Title': 'Private title',
    'Content': 'secret',
    'Usn': 3,
    'IsPrivate': true,
  });
  final books = [
    Notebook.fromJson({'NotebookId': 'root', 'IsPrivate': true}),
    Notebook.fromJson({'NotebookId': 'child', 'ParentNotebookId': 'root'}),
    Notebook.fromJson({'NotebookId': 'public'}),
  ];
  test('private state survives model copies and inherits all ancestors', () {
    expect(note.copyWith(title: 'Edit').isPrivate, true);
    expect(privateNotebookIds(books), {'root', 'child'});
    expect(
      privateNotebookIds([
        Notebook.fromJson({'NotebookId': 'cycle', 'ParentNotebookId': 'cycle'}),
      ]),
      {'cycle'},
    );
  });
  test(
    'both privacy endpoints send booleans and USN as JSON with bearer',
    () async {
      var calls = 0;
      final api = Api2Client(
        httpClient: MockClient((request) async {
          calls++;
          expect(
            request.url.path,
            calls == 1 ? '/api2/note/private' : '/api2/notebook/private',
          );
          expect(request.headers['content-type'], 'application/json');
          expect(request.headers['Authorization'], 'Bearer token');
          expect(jsonDecode(request.body), {
            calls == 1 ? 'noteId' : 'notebookId': id,
            'private': calls == 1,
            'usn': 3,
          });
          return http.Response('{"Ok":true,"Usn":4}', 200);
        }),
      );
      for (final notebook in [false, true]) {
        expect(
          await api.setPrivate(
            server: Uri.parse('https://notes.test'),
            token: 'token',
            id: id,
            notebook: notebook,
            private: !notebook,
            usn: 3,
          ),
          4,
        );
      }
    },
  );
  test('proxy is JSON POST only and keeps captured account', () async {
    final api = Api2Client(
      httpClient: MockClient((r) async {
        expect(r.url.path, '/api2/ai/proxy');
        expect(r.method, 'POST');
        expect(r.headers['Authorization'], 'Bearer t');
        return http.Response('{"Ok":true,"Result":{}}', 200);
      }),
    );
    await api.aiRequest(
      server: Uri.parse('https://notes.test'),
      token: 't',
      path: '/api2/ai/proxy',
      method: 'POST',
      body: {},
    );
    expect(
      () => api.aiRequest(
        server: Uri.parse('https://notes.test'),
        token: 't',
        path: '/api2/ai/proxy',
      ),
      throwsA(anything),
    );
  });
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  test(
    'SQLite persists private note, notebook, summary and toggle USN',
    () async {
      final db = await AppDatabase.open(databasePath: inMemoryDatabasePath);
      addTearDown(db.raw.close);
      final account = Account(
        userId: 'owner',
        server: Uri.parse('https://notes.test'),
        username: 'owner',
        email: '',
        logo: '',
      );
      await db.replaceSnapshot(
        account: account,
        notebooks: books,
        notes: [note],
        tags: [],
        lastSyncUsn: 3,
      );
      expect(
        (await db.notebooks(account.cacheKey))
            .firstWhere((b) => b.notebookId == 'root')
            .isPrivate,
        true,
      );
      expect(
        (await db.notes(
          account.cacheKey,
          includeContent: false,
        )).single.isPrivate,
        true,
      );
      await db.cachePrivacy(
        account.cacheKey,
        id,
        notebook: false,
        private: false,
        usn: 4,
      );
      final saved = await db.cachedNote(account.cacheKey, id);
      expect(saved!.isPrivate, false);
      expect(saved.usn, 4);
      expect(saved.content, 'secret');
    },
  );

  test(
    'schema 24 upgrade preserves existing notes and starts non-private',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'gemsnote-privacy-upgrade-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = '${directory.path}/cache.sqlite';
      var db = await AppDatabase.open(databasePath: file);
      final account = Account(
        userId: 'owner',
        server: Uri.parse('https://notes.test'),
        username: 'owner',
        email: '',
        logo: '',
      );
      await db.replaceSnapshot(
        account: account,
        notebooks: books,
        notes: [note],
        tags: [],
        lastSyncUsn: 3,
      );
      await db.raw.execute('ALTER TABLE notes DROP COLUMN is_private');
      await db.raw.execute('ALTER TABLE notebooks DROP COLUMN is_private');
      await db.raw.setVersion(24);
      await db.raw.close();
      db = await AppDatabase.open(databasePath: file);
      addTearDown(db.raw.close);
      expect((await db.cachedNote(account.cacheKey, id))!.content, 'secret');
      expect((await db.cachedNote(account.cacheKey, id))!.isPrivate, false);
      expect(
        (await db.notebooks(account.cacheKey)).every((b) => !b.isPrivate),
        true,
      );
    },
  );

  testWidgets('private note reader shows a lock and icon toggle', (
    tester,
  ) async {
    var toggled = false;
    await tester.pumpWidget(
      MaterialApp(
        home: NoteReaderPage(
          note: note.copyWith(isMarkdown: true),
          onTogglePrivate: () async {
            toggled = true;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.lock_outline), findsWidgets);
    await tester.tap(find.byTooltip('取消私有'));
    await tester.pumpAndSettle();
    expect(toggled, true);
  });
  test(
    'private reads always ask even in full mode and history asks again',
    () async {
      var grants = 0, calls = 0;
      final harness = AiClientHarness(
        currentId: id,
        request: (payload) async {
          calls++;
          return {
            'Result': {
              'message': {'role': 'assistant', 'content': 'done'},
            },
          };
        },
        loadNote: (_) async => note,
        loadBooks: () async => books,
        loadNotes: () async => [note],
        save: (_, _) async {},
        review: (_, _) async => true,
        authorize: (n, private) async {
          expect(private, true);
          grants++;
          return true;
        },
        message: (_) {},
        check: () async {},
        mode: () => AiAuthorization.full,
        create: (_, _, _, _) async => throw UnimplementedError(),
        share: (_, _) async {},
        confirmOperation: (_, _) async => true,
      );
      await harness.execute('read_note', {'noteId': id});
      await harness.execute('read_note', {'noteId': id});
      expect(grants, 2);
      await harness.run('again', {'id': id, 'version': 1});
      expect(grants, 3);
      expect(calls, 1);
      expect(
        await harness.execute('search_notes', {'query': 'Private'}),
        isEmpty,
      );
      expect(
        (await harness.execute('list_notebooks', {})) as List,
        hasLength(1),
      );
    },
  );
  test(
    'denied private read never returns content or records a tool body',
    () async {
      final harness = AiClientHarness(
        currentId: id,
        request: (_) async => throw UnimplementedError(),
        loadNote: (_) async => note,
        loadBooks: () async => books,
        loadNotes: () async => [note],
        save: (_, _) async {},
        review: (_, _) async => true,
        authorize: (_, _) async => false,
        message: (_) {},
        check: () async {},
        mode: () => AiAuthorization.full,
        create: (_, _, _, _) async => throw UnimplementedError(),
        share: (_, _) async {},
        confirmOperation: (_, _) async => true,
      );
      await expectLater(
        harness.execute('read_note', {'noteId': id}),
        throwsA(anything),
      );
      expect(jsonEncode(harness.messages), isNot(contains('secret')));
      await expectLater(
        harness.execute('edit_note', {
          'noteId': id,
          'oldText': 'secret',
          'newText': 'overwrite',
        }),
        throwsA(anything),
      );
    },
  );
}
