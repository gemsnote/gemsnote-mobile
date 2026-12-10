import 'dart:convert';
import 'dart:async';

import 'package:gemsnote/core/async/cancellation.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:gemsnote/core/api/api2_client.dart';
import 'package:gemsnote/core/api/api_exception.dart';
import 'package:gemsnote/domain/models/shared_note.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final server = Uri.parse('https://example.test/');
  test('cancels an active batch and waits for server stop without starting a second batch', () async {
    final cancellation = Cancellation();
    final started = Completer<void>();
    final blocked = Completer<http.Response>();
    var batches = 0, cancels = 0;
    final api = Api2Client(
      httpClient: MockClient((request) async {
        if (request.url.path == '/api2/notebook/copyShared') {
          batches++;
          started.complete();
          return blocked.future;
        }
        expect(request.url.path, '/api2/notebook/cancelCopy');
        expect(jsonDecode(request.body), {'copyId': 'fixed-job'});
        cancels++;
        return http.Response(
          jsonEncode({
            'Ok': true,
            'CopyId': 'fixed-job',
            'CopiedNotes': 3,
            'TotalNotes': 200,
            'Complete': false,
            'CancelRequested': true,
            'Cancelled': cancels > 1,
          }),
          200,
        );
      }),
    );
    final pending = api.notebookSharing(
      server: server,
      token: 'fixture',
      action: 'copyShared',
      body: {'copyId': 'fixed-job', 'notebookId': 'book', 'ownerId': 'owner'},
      cancellation: cancellation,
    );
    await started.future;
    cancellation.cancel();
    final result = await pending;
    expect(result['Cancelled'], true);
    expect(result['CopiedNotes'], 3);
    expect(batches, 1);
    expect(cancels, 2);
    blocked.complete(
      http.Response(
        jsonEncode({
          'Ok': true,
          'Complete': false,
          'CopyId': 'fixed-job',
          'CopiedNotes': 100,
          'TotalNotes': 200,
        }),
        200,
      ),
    );
  });
  test('1101 notes use 12 requests and one durable copy ID', () async {
    var copied = 0, calls = 0;
    final progress = <int>[];
    final api = Api2Client(
      httpClient: MockClient((request) async {
        final body = jsonDecode(request.body) as Map;
        expect(body['copyId'], 'fixed-job');
        expect(body['batchSize'], 100);
        calls++;
        copied = (copied + 100).clamp(0, 1101);
        return http.Response(
          jsonEncode({
            'Ok': true,
            'CopyId': 'fixed-job',
            'NotebookId': 'target',
            'CopiedNotes': copied,
            'TotalNotes': 1101,
            'Complete': copied == 1101,
          }),
          200,
        );
      }),
    );
    final result = await api.notebookSharing(
      server: server,
      token: 'fixture',
      action: 'copyShared',
      body: {'notebookId': 'source', 'ownerId': 'owner', 'copyId': 'fixed-job'},
      onProgress: (count, total) {
        expect(total, 1101);
        progress.add(count);
      },
    );
    expect(calls, 12);
    expect(progress, [
      100,
      200,
      300,
      400,
      500,
      600,
      700,
      800,
      900,
      1000,
      1100,
      1101,
    ]);
    expect(result['Complete'], true);
  });
  test(
    'a lost 504 batch response retries without allocating another copy ID',
    () async {
      var calls = 0;
      final ids = <String>[];
      final api = Api2Client(
        httpClient: MockClient((request) async {
          final body = jsonDecode(request.body) as Map;
          ids.add(body['copyId'] as String);
          if (++calls == 1) return http.Response('gateway timeout', 504);
          return http.Response(
            jsonEncode({
              'Ok': true,
              'CopyId': body['copyId'],
              'CopiedNotes': 200,
              'TotalNotes': 200,
              'Complete': true,
            }),
            200,
          );
        }),
      );
      await api.notebookSharing(
        server: server,
        token: 'fixture',
        action: 'copyShared',
        body: {'notebookId': 'source', 'ownerId': 'owner'},
      );
      expect(calls, 2);
      expect(ids.toSet().length, 1);
    },
  );
  test('incomplete completion receipt is rejected', () async {
    final api = Api2Client(
      httpClient: MockClient((request) async {
        final body = jsonDecode(request.body) as Map;
        return http.Response(
          jsonEncode({
            'Ok': true,
            'CopyId': body['copyId'],
            'CopiedNotes': 99,
            'TotalNotes': 100,
            'Complete': true,
          }),
          200,
        );
      }),
    );
    await expectLater(
      api.notebookSharing(
        server: server,
        token: 'fixture',
        action: 'copyShared',
        body: {'notebookId': 'source', 'ownerId': 'owner'},
      ),
      throwsA(
        isA<ApiException>().having(
          (e) => e.code,
          'code',
          'notebookCopyIncomplete',
        ),
      ),
    );
  });
  for (final kind in ['note', 'notebook']) {
    test('copy targets $kind use authenticated API2 JSON', () async {
      final api = Api2Client(
        httpClient: MockClient((request) async {
          expect(request.method, 'POST');
          expect(request.url.path, '/api2/share/copyTargets');
          expect(request.headers['authorization'], 'Bearer fixture');
          expect(jsonDecode(request.body), {
            'ownerId': 'owner',
            'sourceId': 'source',
            'kind': kind,
          });
          return http.Response(jsonEncode({'Ok': true, 'Targets': []}), 200);
        }),
      );
      expect(
        await api.sharedCopyTargets(
          server: server,
          token: 'fixture',
          ownerId: 'owner',
          sourceId: 'source',
          kind: kind,
        ),
        isEmpty,
      );
    });
  }
  test('updating shared note preserves selected copy ID and permits its existing notebook', () async {
    final api = Api2Client(
      httpClient: MockClient((request) async {
        expect(request.url.path, '/api2/note/copySharedNote');
        expect(request.bodyFields['copyMode'], 'update');
        expect(request.bodyFields['targetId'], 'copy');
        expect(request.bodyFields['usn'], '7');
        return http.Response(
          jsonEncode({
            'Ok': true,
            'Item': [
              {'NoteId': 'copy', 'UserId': 'user', 'NotebookId': 'existing'},
            ],
          }),
          200,
        );
      }),
    );
    await api.copySharedNote(
      server: server,
      token: 'fixture',
      shared: SharedNote.fromJson({
        'NoteId': '507f1f77bcf86cd799439011',
        'OwnerUserId': '507f1f77bcf86cd799439012',
        'Title': 'Shared',
        'IsMarkdown': true,
        'Version': 'a' * 64,
      }),
      notebookId: 'destination',
      policy: {'copyMode': 'update', 'targetId': 'copy', 'usn': 7},
    );
  });
  test(
    'notebook update forwards provenance and preserves failure code',
    () async {
      final api = Api2Client(
        httpClient: MockClient((request) async {
          expect(request.url.path, '/api2/notebook/copyShared');
          final body = jsonDecode(request.body) as Map<String, dynamic>;
          expect(body.remove('batchSize'), 100);
          expect(body.remove('copyId'), matches(RegExp(r'^[0-9a-f]{24}$')));
          expect(body, {
            'notebookId': 'source',
            'ownerId': 'owner',
            'copyMode': 'update',
            'targetId': 'copy',
            'usn': 7,
          });
          return http.Response('{"Ok":false,"Msg":"conflict"}', 200);
        }),
      );
      await expectLater(
        api.notebookSharing(
          server: server,
          token: 'fixture',
          action: 'copyShared',
          body: {
            'notebookId': 'source',
            'ownerId': 'owner',
            'copyMode': 'update',
            'targetId': 'copy',
            'usn': 7,
          },
        ),
        throwsA(isA<ApiException>().having((e) => e.code, 'code', 'conflict')),
      );
    },
  );
}
