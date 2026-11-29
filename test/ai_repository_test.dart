import 'dart:convert';

import 'package:crypto/crypto.dart' as crypto;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:gemsnote/core/api/api2_client.dart';
import 'package:gemsnote/core/api/api_exception.dart';
import 'package:gemsnote/data/database/app_database.dart';
import 'package:gemsnote/domain/models/account.dart';
import 'package:gemsnote/domain/models/note.dart';
import 'package:gemsnote/domain/models/notebook.dart';
import 'package:gemsnote/repositories/auth_repository.dart';
import 'package:gemsnote/sync/sync_coordinator.dart';

import 'data/cached_login_test.dart' show MemorySessions;

class AiFixtureSync extends SyncCoordinator {
  AiFixtureSync(super.api, super.database);
  int syncs = 0;
  Future<void> Function()? download;
  @override
  Future<void> synchronize({
    required Account account,
    required String token,
    SyncProgressCallback? onProgress,
  }) async {
    syncs++;
    await download?.call();
  }

  @override
  Future<void> runMetadataUpdate(
    Future<void> Function() action, {
    Account? account,
    String? token,
  }) => action();
}

void main() {
  test(
    'transfer approval protects other dirty notes and refreshes the copy ID',
    () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final database = await AppDatabase.open(
        databasePath: inMemoryDatabasePath,
      );
      addTearDown(database.raw.close);
      final account = Account(
        userId: '507f1f77bcf86cd799439011',
        server: Uri.parse('https://notes.example'),
        username: 'owner',
        email: '',
        logo: '',
      );
      const anchorId = '507f1f77bcf86cd799439012',
          sourceId = '507f1f77bcf86cd799439016',
          resultId = '507f1f77bcf86cd799439017',
          book = '507f1f77bcf86cd799439013',
          target = '507f1f77bcf86cd799439018',
          runId = '507f1f77bcf86cd799439014';
      final anchor = Note.fromJson({
        'NoteId': anchorId,
        'NotebookId': book,
        'UserId': account.userId,
        'Title': 'Anchor',
        'Content': 'Anchor body',
        'Tags': [],
        'Usn': 7,
        'IsMarkdown': true,
      });
      final source = anchor.copyWith(
        noteId: sourceId,
        title: 'Source',
        content: 'Source body',
        tags: ['keep'],
        usn: 9,
      );
      await database.replaceSnapshot(
        account: account,
        notebooks: [
          Notebook.fromJson({'NotebookId': book, 'Title': 'Book', 'Usn': 1}),
          Notebook.fromJson({
            'NotebookId': target,
            'Title': 'Target',
            'Usn': 4,
          }),
        ],
        notes: [anchor, source],
        tags: [],
        lastSyncUsn: 9,
      );
      final sessions = MemorySessions();
      await sessions.write(account.cacheKey, 'fixture-token');
      var approvals = 0;
      var run = <String, Object?>{
        'id': runId,
        'noteId': anchorId,
        'status': 'awaiting_approval',
        'proposalStatus': 'pending',
        'proposalDigest': 'a' * 64,
        'snapshot': {
          'title': anchor.title,
          'content': anchor.content,
          'tags': anchor.tags,
          'usn': 7,
        },
        'proposal': {
          'transfer': {
            'operation': 'copy',
            'source': {
              'noteId': sourceId,
              'notebookId': book,
              'title': source.title,
              'tags': source.tags,
              'usn': 9,
              'markdown': true,
              'contentDigest': crypto.sha256
                  .convert(utf8.encode(source.content))
                  .toString(),
            },
            'targetNotebook': {'id': target, 'title': 'Target', 'usn': 4},
            'resultNoteId': resultId,
          },
        },
      };
      final api = Api2Client(
        httpClient: MockClient((request) async {
          if (request.method == 'POST' &&
              request.url.path.endsWith('/approve')) {
            approvals++;
            run = {
              ...run,
              'status': 'completed',
              'proposalStatus': 'approved',
              'resultUsn': 90,
              'resultNoteId': resultId,
            };
          }
          return http.Response(jsonEncode({'Ok': true, 'Run': run}), 200);
        }),
      );
      final sync = AiFixtureSync(api, database);
      final repo = AuthRepository(api, database, sessions, sync);
      final channel = await repo.openAI(
        StoredSession(account: account, token: 'fixture-token'),
      );
      addTearDown(channel.dispose);
      await database.saveLocalNote(
        account.cacheKey,
        source.copyWith(content: 'Keep this local draft'),
      );
      await expectLater(
        channel.approve(run),
        throwsA(
          isA<ApiException>().having((e) => e.code, 'code', 'aiNoteChanged'),
        ),
      );
      expect(approvals, 0);
      expect(
        (await database.cachedNote(account.cacheKey, sourceId))!.content,
        'Keep this local draft',
      );
      await database.raw.update(
        'notes',
        {'content': source.content, 'is_dirty': 0},
        where: 'account_id=? AND server_id=?',
        whereArgs: [account.cacheKey, sourceId],
      );
      await database.raw.update(
        'notebooks',
        {'is_dirty': 1},
        where: 'account_id=? AND server_id=?',
        whereArgs: [account.cacheKey, target],
      );
      await expectLater(
        channel.approve(run),
        throwsA(
          isA<ApiException>().having((e) => e.code, 'code', 'aiNoteChanged'),
        ),
      );
      expect(approvals, 0);
      await database.raw.update(
        'notebooks',
        {'is_dirty': 0},
        where: 'account_id=? AND server_id=?',
        whereArgs: [account.cacheKey, target],
      );
      sync.download = () async {
        final rows = await database.raw.query(
          'notes',
          where: 'account_id=? AND server_id=?',
          whereArgs: [account.cacheKey, sourceId],
        );
        await database.raw.insert('notes', {
          ...rows.single,
          'server_id': resultId,
          'notebook_server_id': target,
          'title': 'Copy',
          'usn': 90,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      };
      final result = await channel.approve(run);
      expect(result['resultNoteId'], resultId);
      expect(result['localRefreshPending'], isNot(true));
      expect((await database.cachedNote(account.cacheKey, anchorId))!.usn, 7);
      expect(
        (await database.cachedNote(account.cacheKey, sourceId))!.content,
        source.content,
      );
      expect((await database.cachedNote(account.cacheKey, resultId))!.usn, 90);
      await channel.approve(result);
      expect(approvals, 1);
    },
  );
  test('mobile approval preserves dirty data and refreshes once after server commit', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final database = await AppDatabase.open(databasePath: inMemoryDatabasePath);
    addTearDown(database.raw.close);
    final account = Account(
      userId: '507f1f77bcf86cd799439011',
      server: Uri.parse('https://notes.example/'),
      username: 'owner',
      email: '',
      logo: '',
    );
    const noteId = '507f1f77bcf86cd799439012',
        book = '507f1f77bcf86cd799439013',
        runId = '507f1f77bcf86cd799439014';
    final note = Note.fromJson({
      'NoteId': noteId,
      'NotebookId': book,
      'UserId': account.userId,
      'Title': 'Before',
      'Content': 'Before body',
      'Tags': [],
      'Usn': 7,
      'IsMarkdown': true,
    });
    await database.replaceSnapshot(
      account: account,
      notebooks: [
        Notebook.fromJson({'NotebookId': book, 'Title': 'Book', 'Usn': 1}),
      ],
      notes: [note],
      tags: [],
      lastSyncUsn: 7,
    );
    final sessions = MemorySessions();
    await sessions.write(account.cacheKey, 'fixture-token');
    var approvals = 0;
    var run = <String, Object?>{
      'id': runId,
      'noteId': noteId,
      'status': 'awaiting_approval',
      'proposalStatus': 'pending',
      'proposalDigest': 'a' * 64,
      'snapshot': {
        'title': note.title,
        'content': note.content,
        'tags': note.tags,
        'usn': 7,
      },
      'proposal': {'title': 'After', 'content': 'After body', 'tags': []},
    };
    final api = Api2Client(
      httpClient: MockClient((request) async {
        expect(request.url.host, 'notes.example');
        expect(request.headers['Authorization'], 'Bearer fixture-token');
        if (request.method == 'POST' && request.url.path.endsWith('/approve')) {
          approvals++;
          run = {
            ...run,
            'status': 'completed',
            'proposalStatus': 'approved',
            'resultUsn': 8,
          };
        }
        return http.Response(jsonEncode({'Ok': true, 'Run': run}), 200);
      }),
    );
    final sync = AiFixtureSync(api, database);
    final repo = AuthRepository(api, database, sessions, sync);
    final channel = await repo.openAI(
      StoredSession(account: account, token: 'fixture-token'),
    );
    addTearDown(channel.dispose);
    final fresh = await channel.prepare(noteId);
    expect(fresh.usn, 7);
    expect(sync.syncs, 1);
    await database.saveLocalNote(
      account.cacheKey,
      note.copyWith(content: 'Local unsynced text'),
    );
    await expectLater(
      channel.approve(run),
      throwsA(
        isA<ApiException>().having((e) => e.code, 'code', 'aiNoteChanged'),
      ),
    );
    expect(approvals, 0);
    expect(
      (await database.cachedNote(account.cacheKey, noteId))!.content,
      'Local unsynced text',
    );
    await database.raw.update(
      'notes',
      {'content': 'Before body', 'is_dirty': 0},
      where: 'account_id=? AND server_id=?',
      whereArgs: [account.cacheKey, noteId],
    );
    sync.download = () async {
      await database.raw.update(
        'notes',
        {'title': 'After', 'content': 'After body', 'usn': 8, 'is_dirty': 0},
        where: 'account_id=? AND server_id=?',
        whereArgs: [account.cacheKey, noteId],
      );
    };
    final result = await channel.approve(run);
    expect(result['proposalStatus'], 'approved');
    expect(approvals, 1);
    expect(
      (await database.cachedNote(account.cacheKey, noteId))!.content,
      'After body',
    );
    // A lost client response can retry the old proposal without reapplying it.
    await channel.approve(result);
    expect(approvals, 1);
  });
}
