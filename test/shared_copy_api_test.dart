import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gemsnote/core/api/api2_client.dart';
import 'package:gemsnote/core/api/api_exception.dart';
import 'package:gemsnote/domain/models/shared_note.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final server = Uri.parse('https://example.test/');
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
          expect(jsonDecode(request.body), {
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
