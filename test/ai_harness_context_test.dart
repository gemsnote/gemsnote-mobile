import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gemsnote/core/api/api_exception.dart';
import 'package:gemsnote/domain/models/note.dart';
import 'package:gemsnote/services/ai_channel.dart';
import 'package:gemsnote/services/ai_client_harness.dart';

void main() {
  const id = '507f1f77bcf86cd799439011';
  final note = Note.fromJson({
    'NoteId': id,
    'UserId': 'owner',
    'NotebookId': 'book',
    'Title': 'Title',
    'Content': 'Body',
    'Usn': 1,
    'IsMarkdown': true,
  });
  AiClientHarness fixture(Future<AiJson> Function(AiJson) request) =>
      AiClientHarness(
        currentId: id,
        request: request,
        loadNote: (_) async => note,
        loadBooks: () async => [],
        loadNotes: () async => [note],
        save: (_, _) async {},
        review: (_, _) async => true,
        authorize: (_, _) async => true,
        message: (_) {},
        check: () async {},
        mode: () => AiAuthorization.full,
        create: (_, _, _, _) async => throw UnimplementedError(),
        share: (_, _) async {},
        confirmOperation: (_, _) async => true,
      );
  test(
    'client can continue beyond eight rounds with one server run ID',
    () async {
      final payloads = <AiJson>[];
      final agent = fixture((payload) async {
        payloads.add(jsonDecode(jsonEncode(payload)) as AiJson);
        return {
          'Result': {
            'message': {
              'role': 'assistant',
              'content': '',
              if (payloads.length <= 12)
                'tool_calls': [
                  {
                    'id': 'read${payloads.length}',
                    'type': 'function',
                    'function': {
                      'name': 'read_note',
                      'arguments': jsonEncode({'noteId': id}),
                    },
                  },
                ],
            },
          },
        };
      });
      await agent.run('Read', {'id': id, 'version': 1});
      expect(payloads.length, 13);
      expect(payloads.map((p) => p['runId']).toSet().length, 1);
    },
  );
  test(
    'server compression replaces only model history and tracks archived turns',
    () async {
      final agent = fixture(
        (_) async => {
          'Result': {
            'compacted': true,
            'history': [
              {'role': 'system', 'content': 'Rules'},
              {'role': 'user', 'content': 'Memory', 'memory': true},
              {'role': 'user', 'content': 'Current'},
            ],
            'message': {'role': 'assistant', 'content': 'Done'},
          },
        },
      );
      agent.messages.addAll([
        {'role': 'system', 'content': 'Rules'},
        {'role': 'user', 'content': 'Old'},
        {'role': 'assistant', 'content': 'Answer'},
      ]);
      await agent.run('Current', {'id': id, 'version': 1});
      expect(agent.messages.map((m) => m['content']), [
        'Rules',
        'Memory',
        'Current',
        'Done',
      ]);
      expect(
        () => agent.rewindToUser(0),
        throwsA(
          isA<ApiException>().having(
            (e) => e.code,
            'code',
            'aiHistoryCompacted',
          ),
        ),
      );
      expect(agent.rewindToUser(1), true);
      expect(agent.messages.map((m) => m['content']), ['Rules', 'Memory']);
    },
  );
}
