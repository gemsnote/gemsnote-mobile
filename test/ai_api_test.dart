import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:gemsnote/core/api/api2_client.dart';
import 'package:gemsnote/core/async/cancellation.dart';

void main() {
  const id = '507f1f77bcf86cd799439011';
  final server = Uri.parse('https://captured.example');
  test(
    'handoff review only allows API2 GET with captured credentials',
    () async {
      var calls = 0;
      final client = Api2Client(
        httpClient: MockClient((request) async {
          calls++;
          expect(request.url.path, '/api2/ai/sessions/$id/handoff');
          expect(request.method, 'GET');
          expect(request.headers['Authorization'], 'Bearer captured-token');
          expect(request.url.queryParameters.containsKey('token'), isFalse);
          return http.Response('{"Ok":true,"Handoff":{}}', 200);
        }),
      );
      await client.aiRequest(
        server: server,
        token: 'captured-token',
        path: '/api2/ai/sessions/$id/handoff',
      );
      expect(
        () => client.aiRequest(
          server: server,
          token: 'captured-token',
          path: '/api2/ai/sessions/$id/handoff',
          method: 'POST',
        ),
        throwsA(anything),
      );
      expect(
        () => client.aiRequest(
          server: server,
          token: 'captured-token',
          path: '/api2/ai/profiles/$id/handoff',
        ),
        throwsA(anything),
      );
      expect(calls, 1);
    },
  );
  test(
    'selection source is API2 owner-only with the captured server ID',
    () async {
      final client = Api2Client(
        httpClient: MockClient((r) async {
          expect(r.url.path, '/api2/ai/current-note');
          expect(r.method, 'GET');
          expect(r.url.queryParameters['noteId'], id);
          expect(r.url.queryParameters.containsKey('token'), false);
          expect(r.headers['Authorization'], 'Bearer captured-token');
          return http.Response(
            '{"Ok":true,"Note":{},"contentDigest":"fixture"}',
            200,
          );
        }),
      );
      await client.aiRequest(
        server: server,
        token: 'captured-token',
        path: '/api2/ai/current-note',
        query: {'noteId': id},
      );
      expect(
        () => client.aiRequest(
          server: server,
          token: 'captured-token',
          path: '/api2/ai/current-note',
          method: 'POST',
        ),
        throwsA(anything),
      );
    },
  );
  test('AI scope notebooks use server IDs and an opaque cursor', () async {
    var expectedPath = '/api2/ai/notebooks';
    final client = Api2Client(
      httpClient: MockClient((r) async {
        expect(r.method, 'GET');
        expect(r.url.path, expectedPath);
        expect(r.url.queryParameters['cursor'], id);
        expect(r.url.queryParameters['v'], startsWith('mobile_'));
        expect(r.url.queryParameters.keys.toSet(), {'cursor', 'v'});
        expect(r.headers['Authorization'], 'Bearer captured-token');
        return http.Response('{"Ok":true,"Items":[]}', 200);
      }),
    );
    await client.aiRequest(
      server: server,
      token: 'captured-token',
      path: '/api2/ai/notebooks',
      query: {'cursor': id},
    );
    expectedPath = '/api2/ai/shared-notes';
    await client.aiRequest(
      server: server,
      token: 'captured-token',
      path: expectedPath,
      query: {'cursor': id},
    );
    expect(
      () => client.aiRequest(
        server: server,
        token: 'captured-token',
        path: '/api2/ai/notebooks',
        method: 'POST',
      ),
      throwsA(anything),
    );
  });
  test('cancelled AI stream does not contact the server', () async {
    var requests = 0;
    final client = Api2Client(
      httpClient: MockClient((r) async {
        requests++;
        return http.Response('', 200);
      }),
    );
    final cancellation = Cancellation()..cancel();
    await expectLater(
      client
          .aiEvents(
            server: server,
            token: 'captured-token',
            runId: id,
            cancellation: cancellation,
          )
          .toList(),
      throwsA(isA<SyncCancelled>()),
    );
    expect(requests, 0);
  });
  test(
    'AI JSON uses explicit methods and captured Bearer, never legacy paths',
    () async {
      final received = <http.Request>[];
      final client = Api2Client(
        httpClient: MockClient((r) async {
          received.add(r);
          expect(r.followRedirects, false);
          expect(r.url.host, 'captured.example');
          expect(r.headers['Authorization'], 'Bearer captured-token');
          expect(r.url.queryParameters.containsKey('token'), false);
          expect(jsonDecode(r.body), {'version': 2, 'apiKey': 'fixture-only'});
          return http.Response('{"Ok":true}', 200);
        }),
      );
      for (final method in ['PATCH', 'DELETE']) {
        await client.aiRequest(
          server: server,
          token: 'captured-token',
          path: '/api2/ai/profiles/$id',
          method: method,
          body: {'version': 2, 'apiKey': 'fixture-only'},
        );
      }
      expect(received.map((r) => r.method), ['PATCH', 'DELETE']);
      expect(
        () => client.aiRequest(
          server: server,
          token: 'token',
          path: '/api/auth/login',
        ),
        throwsA(anything),
      );
      expect(
        () => client.aiRequest(
          server: server,
          token: 'token',
          path: '/api2/ai/runs/$id/approve',
        ),
        throwsA(anything),
      );
    },
  );
  test('AI stream decodes Unicode and preserves event cursors', () async {
    final client = Api2Client(
      httpClient: MockClient((r) async {
        expect(r.url.path, '/api2/ai/runs/$id/events');
        expect(r.headers['Authorization'], 'Bearer captured-token');
        return http.Response.bytes(
          utf8.encode(
            'id: 1-0\nevent: delta\ndata: {"text":"珠玑"}\n\nevent: end\ndata: {}\n\n',
          ),
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      }),
    );
    final events = await client
        .aiEvents(
          server: server,
          token: 'captured-token',
          runId: id,
          cancellation: Cancellation(),
        )
        .toList();
    expect(events.first.id, '1-0');
    expect(events.first.type, 'delta');
    expect(events.first.data, {'text': '珠玑'});
    expect(events.last.type, 'end');
  });
  test('AI proxy receives its result after SSE heartbeats', () async {
    final client = Api2Client(
      httpClient: MockClient((request) async {
        expect(request.url.path, '/api2/ai/proxy');
        expect(request.headers['Accept'], 'text/event-stream');
        expect(request.headers['Authorization'], 'Bearer captured-token');
        return http.Response(
          ': keep-alive\n\nevent: delta\ndata: {"text":"checking"}\n\n'
          ': keep-alive\n\nevent: result\ndata: {"message":{"content":"complete"}}\n\n',
          200,
          headers: {'content-type': 'text/event-stream'},
        );
      }),
    );
    final result = await client.aiRequest(
      server: server,
      token: 'captured-token',
      path: '/api2/ai/proxy',
      method: 'POST',
      body: {},
    );
    expect(result['Result'], {
      'message': {'content': 'complete'},
    });
  });

  test('AI proxy accepts JSON from earlier API2 servers', () async {
    final client = Api2Client(
      httpClient: MockClient(
        (_) async => http.Response(
          '{"Ok":true,"Result":{"message":{"content":"complete"}}}',
          200,
          headers: {'content-type': 'application/json'},
        ),
      ),
    );
    final result = await client.aiRequest(
      server: server,
      token: 'captured-token',
      path: '/api2/ai/proxy',
      method: 'POST',
      body: {},
    );
    expect(result['Result'], {
      'message': {'content': 'complete'},
    });
  });
}
