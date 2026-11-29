import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:gemsnote/core/api/api2_client.dart';
import 'package:gemsnote/core/async/cancellation.dart';
import 'package:gemsnote/domain/models/account.dart';
import 'package:gemsnote/domain/models/note.dart';
import 'package:gemsnote/services/ai_channel.dart';

void main() {
  const runId = '507f1f77bcf86cd799439011';
  final account = Account(
    userId: 'owner',
    server: Uri.parse('https://old-account.example/'),
    username: 'same-name',
    email: '',
    logo: '',
  );
  test(
    'channel cancels remote runs using captured credentials when closed',
    () async {
      final requests = <http.Request>[];
      var active = true;
      final cancelled = Completer<void>();
      final api = Api2Client(
        httpClient: MockClient((request) async {
          requests.add(request);
          expect(request.url.host, 'old-account.example');
          expect(request.headers['Authorization'], 'Bearer old-token');
          if (request.url.path.endsWith('/cancel')) {
            cancelled.complete();
            return http.Response('{"Ok":true}', 200);
          }
          return http.Response(
            jsonEncode({
              'Ok': true,
              'Run': {'id': runId, 'status': 'running'},
            }),
            200,
          );
        }),
      );
      final channel = AiChannel(
        api: api,
        account: account,
        token: 'old-token',
        validate: () async {
          if (!active) throw const SyncCancelled();
        },
        prepareNote: (_) async => throw UnimplementedError(),
        approveRun: (_) async => throw UnimplementedError(),
        onClose: () {},
      );
      await channel.request('/api2/ai/runs/$runId');
      active = false;
      channel.close();
      await cancelled.future.timeout(const Duration(seconds: 1));
      await expectLater(
        channel.request('/api2/ai/profiles'),
        throwsA(isA<SyncCancelled>()),
      );
      expect(requests.length, 2);
      channel.dispose();
    },
  );
  test('late response from an old account is never returned', () async {
    var active = true;
    final response = Completer<http.Response>();
    final api = Api2Client(httpClient: MockClient((_) => response.future));
    final channel = AiChannel(
      api: api,
      account: account,
      token: 'old-token',
      validate: () async {
        if (!active) throw const SyncCancelled();
      },
      prepareNote: (_) async => throw UnimplementedError(),
      approveRun: (_) async => throw UnimplementedError(),
      onClose: () {},
    );
    final task = channel.request('/api2/ai/profiles');
    await Future<void>.delayed(Duration.zero);
    active = false;
    response.complete(
      http.Response('{"Ok":true,"Profiles":["old secret metadata"]}', 200),
    );
    await expectLater(task, throwsA(isA<SyncCancelled>()));
    channel.dispose();
  });
  test('prepare cannot return a note after account changes', () async {
    var active = true;
    final result = Completer<Note>();
    final channel = AiChannel(
      api: Api2Client(
        httpClient: MockClient((_) async => http.Response('{}', 200)),
      ),
      account: account,
      token: 'old-token',
      validate: () async {
        if (!active) throw const SyncCancelled();
      },
      prepareNote: (_) => result.future,
      approveRun: (_) async => throw UnimplementedError(),
      onClose: () {},
    );
    final task = channel.prepare('note');
    await Future<void>.delayed(Duration.zero);
    active = false;
    result.complete(Note.fromJson({'NoteId': 'note', 'Title': 'old'}));
    await expectLater(task, throwsA(isA<SyncCancelled>()));
    channel.dispose();
  });
}
