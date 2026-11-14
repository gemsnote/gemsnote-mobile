import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gemsnote/core/api/api2_client.dart';
import 'package:gemsnote/core/api/api_exception.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final server = Uri.parse('https://notes.example.test');
  test(
    'body batches split on byte budget and preserve empty content',
    () async {
      final sizes = <int>[];
      final api = Api2Client(
        httpClient: MockClient((r) async {
          expect(r.method, 'POST');
          expect(r.url.path, '/api2/note/getNoteContents');
          final ids = (jsonDecode(r.body) as Map)['noteIds'] as List;
          sizes.add(ids.length);
          if (ids.length > 1) {
            return http.Response('{"Ok":false,"Msg":"noteBatchTooLarge"}', 413);
          }
          return http.Response(
            jsonEncode([
              {'NoteId': ids.single, 'Content': '', 'Usn': 3},
            ]),
            200,
          );
        }),
      );
      final result = await api.getNoteContents(
        server: server,
        token: 'fixture',
        noteIds: ['a', 'b'],
      );
      expect(sizes, [2, 1, 1]);
      expect(result.map((n) => n.noteId), ['a', 'b']);
      expect(
        result.every((n) => n.contentLoaded && n.content.isEmpty && n.usn == 3),
        true,
      );
    },
  );
  test('body batches never exceed 20 IDs', () async {
    final sizes = <int>[];
    final api = Api2Client(
      httpClient: MockClient((r) async {
        final ids = (jsonDecode(r.body) as Map)['noteIds'] as List;
        sizes.add(ids.length);
        return http.Response(
          jsonEncode([
            for (final id in ids) {'NoteId': id, 'Content': 'body', 'Usn': 1},
          ]),
          200,
        );
      }),
    );
    final notes = await api.getNoteContents(
      server: server,
      token: 'fixture',
      noteIds: List.generate(45, (i) => '$i'),
    );
    expect(sizes, [20, 20, 5]);
    expect(notes.length, 45);
  });
  for (final body in [
    '[]',
    '[{"NoteId":"other","Content":"x"}]',
    '[{"NoteId":"a"}]',
  ]) {
    test('reject invalid body response $body', () async {
      final api = Api2Client(
        httpClient: MockClient((_) async => http.Response(body, 200)),
      );
      await expectLater(
        api.getNoteContents(server: server, token: 'fixture', noteIds: ['a']),
        throwsA(isA<ApiException>()),
      );
    });
  }
}
