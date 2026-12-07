import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:gemsnote/core/api/api2_client.dart';
import 'package:gemsnote/core/api/api_exception.dart';
import 'package:gemsnote/domain/models/account.dart';
import 'package:gemsnote/services/ai_channel.dart';
import 'package:gemsnote/services/mcp_client.dart';

void main() {
  const id = '507f1f77bcf86cd799439011', revision = 'test-revision';
  late AiChannel channel;
  late McpClient mcp;
  late List<http.Request> requests;
  late List<Map<String, Object?>> confirmations;
  String? saved;
  bool approve = true, lost = false;
  bool approveRetry = false, toolError = false;
  String risk = 'write';
  void Function()? onRetry;
  setUp(() {
    requests = [];
    confirmations = [];
    saved = null;
    approve = true;
    lost = false;
    approveRetry = false;
    toolError = false;
    risk = 'write';
    onRetry = null;
    channel = AiChannel(
      api: Api2Client(
        httpClient: MockClient((r) async {
          requests.add(r);
          expect(r.headers['Authorization'], 'Bearer captured');
          expect(r.url.host, 'fixture.test');
          expect(r.url.queryParameters.containsKey('token'), false);
          Object result = {};
          if (r.url.path.endsWith('/services')) {
            result = {
              'Services': [
                {
                  'service': {'id': id, 'name': 'fixture'},
                  'enabled': true,
                },
              ],
            };
          }
          if (r.url.path.endsWith('/tools')) {
            result = {
              'Total': 1,
              'Tools': [
                {
                  'serviceId': id,
                  'serviceName': 'fixture',
                  'name': 'write',
                  'description': 'test',
                  'inputSchema': {'type': 'object'},
                  'revision': revision,
                  'risk': risk,
                  'identity': 'personal',
                },
              ],
            };
          }
          if (r.url.path.endsWith('/calls') || r.url.path.contains('/calls/')) {
            if (lost && r.method == 'POST') {
              throw http.ClientException('response lost');
            }
            result = {
              'Call': {
                'status': 'completed',
                'result': {
                  'text': toolError ? 'tool failure' : 'safe result',
                  'isError': toolError,
                },
              },
            };
          }
          return http.Response(
            jsonEncode({'Ok': true, ...result as Map}),
            200,
            headers: {'Content-Type': 'application/json'},
          );
        }),
      ),
      account: Account(
        userId: 'owner',
        server: Uri.parse('https://fixture.test/'),
        username: 'owner',
        email: '',
        logo: '',
      ),
      token: 'captured',
      validate: () async {},
      prepareNote: (_) async => throw UnimplementedError(),
      approveRun: (_) async => throw UnimplementedError(),
      onClose: () {},
    );
    mcp = McpClient(
      channel: channel,
      persist: (value) async {
        saved = value;
      },
      confirm: (details) async {
        confirmations.add(details);
        if (details['operation'] == 'mcp_retry') {
          if (approveRetry) {
            lost = false;
            toolError = false;
          }
          onRetry?.call();
          return approveRetry;
        }
        return approve;
      },
      notify: (_) {},
    );
  });
  tearDown(() => channel.dispose());
  Map<String, Object?> args() => {
    'serviceId': id,
    'tool': 'write',
    'revision': revision,
    'arguments': {'text': 'payload'},
  };
  test(
    'catalog discovery and reviewed reads need no prompts even in ask mode',
    () async {
      risk = 'read';
      approve = false;
      await mcp.load();
      await mcp.execute(
        'mcp_find_tools',
        {'query': 'search'},
        ask: true,
        privateSources: [],
      );
      await mcp.execute('mcp_call_tool', args(), ask: true, privateSources: []);
      expect(confirmations, isEmpty);
      expect(requests.where((r) => r.url.path.endsWith('/calls')).length, 1);
    },
  );
  test(
    'private sources still require consent before a reviewed read',
    () async {
      risk = 'read';
      approve = false;
      await mcp.load();
      await mcp.discover('', 0);
      await expectLater(
        mcp.execute(
          'mcp_call_tool',
          args(),
          ask: true,
          privateSources: ['private1'],
        ),
        throwsA(isA<ApiException>()),
      );
      expect(confirmations.single['privateNoteId'], 'private1');
      expect(requests.where((r) => r.url.path.endsWith('/calls')), isEmpty);
    },
  );
  for (final completedError in [false, true]) {
    test(
      'failed call prompts before retry, completedError=$completedError',
      () async {
        risk = 'read';
        approveRetry = true;
        toolError = completedError;
        lost = !completedError;
        await mcp.load();
        await mcp.discover('', 0);
        final result = await mcp.execute(
          'mcp_call_tool',
          args(),
          ask: true,
          privateSources: [],
        );
        expect(result['text'], 'safe result');
        expect(confirmations.single['operation'], 'mcp_retry');
        expect(confirmations.single['uncertain'], !completedError);
        final calls = requests
            .where((r) => r.url.path.endsWith('/calls'))
            .toList();
        expect(calls.length, 2);
        expect(
          jsonDecode(calls[0].body)['id'],
          isNot(jsonDecode(calls[1].body)['id']),
        );
        expect(mcp.pending, isNull);
      },
    );
  }
  test('declining retry preserves an unknown receipt and blocks alternate attempts', () async {
    risk = 'read';
    lost = true;
    await mcp.load();
    await mcp.discover('', 0);
    await expectLater(
      mcp.execute('mcp_call_tool', args(), ask: true, privateSources: []),
      throwsA(isA<ApiException>()),
    );
    expect(confirmations.single['operation'], 'mcp_retry');
    expect(mcp.pending, isNotNull);
    await expectLater(
      mcp.execute('mcp_call_tool', args(), ask: true, privateSources: []),
      throwsA(isA<ApiException>()),
    );
    expect(requests.where((r) => r.url.path.endsWith('/calls')).length, 1);
  });
  test(
    'revoking tool selection during retry keeps the original receipt',
    () async {
      risk = 'read';
      lost = true;
      approveRetry = true;
      onRetry = () => mcp.disabledTools.add('$id:write');
      await mcp.load();
      await mcp.discover('', 0);
      await expectLater(
        mcp.execute('mcp_call_tool', args(), ask: true, privateSources: []),
        throwsA(isA<ApiException>()),
      );
      final calls = requests
          .where((r) => r.url.path.endsWith('/calls'))
          .toList();
      expect(calls.length, 1);
      expect(mcp.pending?['id'], jsonDecode(calls.single.body)['id']);
    },
  );
  test('explicit retry consent also covers an uncertain write without a second ordinary prompt', () async {
    lost = true;
    approveRetry = true;
    await mcp.load();
    await mcp.discover('', 0);
    await mcp.execute('mcp_call_tool', args(), ask: true, privateSources: []);
    expect(confirmations.map((c) => c['operation']), [
      'mcp_call_tool',
      'mcp_retry',
    ]);
    expect(confirmations.last['uncertain'], true);
    expect(confirmations.last['risk'], 'write');
    expect(requests.where((r) => r.url.path.endsWith('/calls')).length, 2);
  });
  test('writes require confirmation even in full mode; private sources each require consent', () async {
    await mcp.load();
    await mcp.discover('', 0);
    final result = await mcp.execute(
      'mcp_call_tool',
      args(),
      ask: false,
      privateSources: ['private1', 'private2'],
    );
    expect(result['text'], 'safe result');
    expect(confirmations.length, 3);
    expect(confirmations[0]['privateNoteId'], 'private1');
    expect(confirmations[1]['privateNoteId'], 'private2');
    expect(confirmations.last['arguments'], {'text': 'payload'});
    expect(saved, null);
  });
  test('denial blocks alternate attempts in the same turn', () async {
    await mcp.load();
    await mcp.discover('', 0);
    approve = false;
    await expectLater(
      mcp.execute('mcp_call_tool', args(), ask: false, privateSources: []),
      throwsA(isA<ApiException>()),
    );
    approve = true;
    await expectLater(
      mcp.execute('mcp_call_tool', args(), ask: false, privateSources: []),
      throwsA(isA<ApiException>()),
    );
    expect(requests.where((r) => r.url.path.endsWith('/calls')), isEmpty);
  });
  test(
    'lost response persists a receipt; recovery queries without replay',
    () async {
      await mcp.load();
      await mcp.discover('', 0);
      lost = true;
      await expectLater(
        mcp.execute('mcp_call_tool', args(), ask: false, privateSources: []),
        throwsA(isA<ApiException>()),
      );
      expect(saved, isNotNull);
      final marker = saved;
      expect(() => mcp.beginTurn(), throwsA(isA<ApiException>()));
      mcp = McpClient(
        channel: channel,
        persist: (v) async {
          saved = v;
        },
        confirm: (_) async => true,
        notify: (_) {},
      );
      mcp.restore(marker);
      lost = false;
      expect((await mcp.recover())['text'], 'safe result');
      expect(saved, null);
      expect(
        requests
            .where((r) => r.url.path == '/api2/mcp/calls' && r.method == 'POST')
            .length,
        1,
      );
      expect(requests.last.method, 'GET');
    },
  );
  test('selection and revisions cannot be forged by the model', () async {
    await mcp.load();
    await mcp.discover('', 0);
    mcp.disabledTools.add('$id:write');
    await expectLater(
      mcp.execute('mcp_call_tool', args(), ask: false, privateSources: []),
      throwsA(isA<ApiException>()),
    );
    expect(requests.where((r) => r.url.path.endsWith('/calls')), isEmpty);
  });
  test('personal connection PUT has a JSON body and captured Bearer', () async {
    await channel.request(
      '/api2/mcp/services/$id/connection',
      method: 'PUT',
      body: {'version': 1, 'enabled': true, 'credential': 'synthetic-only'},
    );
    expect(requests.single.method, 'PUT');
    expect(requests.single.headers['Content-Type'], 'application/json');
    expect(jsonDecode(requests.single.body), {
      'version': 1,
      'enabled': true,
      'credential': 'synthetic-only',
    });
  });
  test(
    'legacy, administrator, query-token and wrong-method routes are rejected',
    () async {
      for (final path in [
        '/api/mcp/services',
        '/api2/admin/mcp/services',
        '/api2/mcp/calls/$id/credential',
      ]) {
        expect(
          () => channel.api.aiRequest(
            server: channel.account.server,
            token: 'captured',
            path: path,
            method: 'POST',
          ),
          throwsA(isA<ApiException>()),
        );
      }
      expect(
        () => channel.api.aiRequest(
          server: channel.account.server,
          token: 'captured',
          path: '/api2/mcp/services',
          query: {'token': 'other'},
        ),
        throwsA(isA<ApiException>()),
      );
      expect(requests, isEmpty);
    },
  );
}
