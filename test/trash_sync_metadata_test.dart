import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gemsnote/core/api/api2_client.dart';
import 'package:gemsnote/data/database/app_database.dart';
import 'package:gemsnote/domain/models/account.dart';
import 'package:gemsnote/sync/sync_coordinator.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });
  test('sync requests bodies only for live notes and downloads original body after restore', () async {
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
      notebooks: [],
      notes: [],
      tags: [],
      lastSyncUsn: 0,
    );
    var restored = false;
    final downloads = <List<dynamic>>[];
    Map<String, Object> archived() => {
      'NoteId': 'trash',
      'NotebookId': 'book',
      'UserId': 'u',
      'Title': 'Archived title',
      'IsTrash': !restored,
      'Usn': restored ? 4 : 2,
    };
    final active = {
      'NoteId': 'live',
      'NotebookId': 'book',
      'UserId': 'u',
      'Title': 'Live title',
      'Usn': 3,
    };
    final api = Api2Client(
      httpClient: MockClient((request) async {
        Object data;
        final after =
            int.tryParse(request.url.queryParameters['afterUsn'] ?? '0') ?? 0;
        switch (request.url.path) {
          case '/api2/user/getSyncState':
            data = {'LastSyncUsn': restored ? 4 : 3};
          case '/api2/notebook/getSyncNotebooks':
            data = after < 1
                ? [
                    {
                      'NotebookId': 'book',
                      'UserId': 'u',
                      'Title': 'Book',
                      'Usn': 1,
                    },
                  ]
                : [];
          case '/api2/note/getSyncNotes':
            data = [
              archived(),
              active,
            ].where((n) => (n['Usn'] as int) > after).toList();
          case '/api2/tag/getSyncTags':
            data = [];
          case '/api2/note/getNoteContents':
            final ids = (jsonDecode(request.body) as Map)['noteIds'] as List;
            downloads.add(ids);
            expect(ids.contains('trash') && !restored, false);
            data = [
              for (final id in ids)
                if (id == 'trash')
                  {...archived(), 'Content': 'original server body'}
                else
                  {...active, 'Content': 'live body'},
            ];
          default:
            throw StateError('unexpected request ${request.url.path}');
        }
        return http.Response(jsonEncode(data), 200);
      }),
    );
    final sync = SyncCoordinator(api, db);
    await sync.synchronize(account: account, token: 'fixture');
    expect(downloads, [
      ['live'],
    ]);
    final trash = await db.cachedNote(account.cacheKey, 'trash');
    expect(trash!.content, '');
    expect(trash.title, 'Archived title');
    expect(trash.notebookId, 'book');
    restored = true;
    await sync.synchronize(account: account, token: 'fixture');
    expect(downloads, [
      ['live'],
      ['trash'],
    ]);
    final recovered = await db.cachedNote(account.cacheKey, 'trash');
    expect(recovered!.isTrash, false);
    expect(recovered.content, 'original server body');
  });
  test('Trash uses 500-record metadata pages and live bodies use 20', () async {
    final db = await AppDatabase.open(databasePath: inMemoryDatabasePath);
    addTearDown(db.raw.close);
    final account = Account(
      userId: 'u',
      server: Uri.parse('https://example.test'),
      username: 'u',
      email: '',
      logo: '',
    );
    final cursors = <int>[];
    final bodySizes = <int>[];
    Map<String, Object> record(int i) => {
      'NoteId': 'n$i',
      'NotebookId': 'book',
      'UserId': 'u',
      'Title': 'Note $i',
      'IsTrash': i <= 1000,
      'Usn': i + 1,
    };
    final api = Api2Client(
      httpClient: MockClient((request) async {
        Object data;
        switch (request.url.path) {
          case '/api2/user/getSyncState':
            data = {'LastSyncUsn': 1042};
          case '/api2/notebook/getSyncNotebooks':
            data = [
              {'NotebookId': 'book', 'UserId': 'u', 'Title': 'Book', 'Usn': 1},
            ];
          case '/api2/tag/getSyncTags':
            data = [];
          case '/api2/note/getSyncNotes':
            expect(request.url.queryParameters['maxEntry'], '500');
            final after = int.parse(request.url.queryParameters['afterUsn']!);
            cursors.add(after);
            data = [
              for (var i = 1; i <= 1041; i++)
                if (i + 1 > after) record(i),
            ].take(500).toList();
          case '/api2/note/getNoteContents':
            final ids = (jsonDecode(request.body) as Map)['noteIds'] as List;
            bodySizes.add(ids.length);
            data = [
              for (final id in ids)
                {
                  ...record(int.parse((id as String).substring(1))),
                  'Content': 'body',
                },
            ];
            for (final id in ids) {
              expect(int.parse((id as String).substring(1)), greaterThan(1000));
            }
          default:
            throw StateError('unexpected endpoint ${request.url.path}');
        }
        return http.Response(jsonEncode(data), 200);
      }),
    );
    final sync = SyncCoordinator(api, db);
    await sync.downloadFreshSnapshot(account: account, token: 'fixture');
    expect(cursors, [0, 501, 1001]);
    expect(bodySizes, [20, 20, 1]);
    final trash = await db.notes(
      account.cacheKey,
      notebookId: 'book',
      trashOnly: true,
      includeContent: false,
    );
    expect(trash, hasLength(1000));
    expect(
      trash.every((note) => !note.contentLoaded && note.content.isEmpty),
      true,
    );
    final live = await db.notes(account.cacheKey, notebookId: 'book');
    expect(live, hasLength(41));
    expect(live.every((note) => note.content == 'body'), true);
    expect(await db.lastSyncUsn(account.cacheKey), 1042);
  });
}
