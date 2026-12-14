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
    'switching profiles preserves the conversation and clears opaque state',
    () async {
      final payloads = <AiJson>[];
      final agent = fixture((payload) async {
        payloads.add(jsonDecode(jsonEncode(payload)) as AiJson);
        return {
          'Result': {
            'message': {
              'role': 'assistant',
              'content': 'Reply',
              'state': 'provider-state',
            },
          },
        };
      });
      const first = {'id': 'first', 'version': 1};
      const second = {'id': 'second', 'version': 1};
      agent.restore({
        'conversationId': id,
        'messages': [
          {'role': 'user', 'content': 'Original prompt'},
          {
            'role': 'assistant',
            'state': 'legacy-state',
            'tool_calls': [
              {'id': 'read1'},
            ],
          },
          {'role': 'tool', 'tool_call_id': 'read1', 'content': 'Tool result'},
        ],
        'readIDs': [id],
      }, savedProfileId: 'first');
      await agent.run('Same profile', first);
      expect((payloads[0]['messages'] as List)[1]['state'], 'legacy-state');

      final state = AiChannel.object(jsonDecode(jsonEncode(agent.snapshot())));
      agent.restore(state, savedProfileId: 'second');
      await agent.run('Switch model', second);
      final history = (payloads[1]['messages'] as List).cast<Map>();
      expect(payloads[1]['conversationId'], id);
      expect(payloads[1]['profileId'], 'second');
      expect(history.any((message) => message.containsKey('state')), isFalse);
      expect(history[0]['content'], 'Original prompt');
      expect(history[2]['content'], 'Tool result');
      expect(history[4]['content'], 'Reply');
      expect(agent.snapshot()['readIDs'], [id]);
      expect(agent.snapshot()['continuationProfile'], second);

      await agent.run('Updated profile', {'id': 'second', 'version': 2});
      expect(
        (payloads[2]['messages'] as List).cast<Map>().any(
          (message) => message.containsKey('state'),
        ),
        isFalse,
      );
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
