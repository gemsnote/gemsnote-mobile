import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gemsnote/core/api/api2_client.dart';
import 'package:gemsnote/core/api/api_exception.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  test(
    'empty trash uses confirmed API2 JSON and current authentication',
    () async {
      var calls = 0;
      final api = Api2Client(
        httpClient: MockClient((request) async {
          calls++;
          expect(request.method, 'POST');
          expect(request.url.path, '/api2/trash/empty');
          expect(request.headers['authorization'], 'Bearer fixture');
          expect(request.headers['content-type'], 'application/json');
          expect(jsonDecode(request.body), {'confirmed': true});
          return http.Response(
            '{"Ok":true,"DeletedNotes":5,"DeletedNotebooks":2}',
            200,
          );
        }),
      );
      await api.emptyTrash(
        server: Uri.parse('https://example.test'),
        token: 'fixture',
      );
      expect(calls, 1);
    },
  );
  test('empty trash propagates server failure', () async {
    final api = Api2Client(
      httpClient: MockClient(
        (_) async => http.Response('{"Ok":false,"Msg":"saveFailed"}', 200),
      ),
    );
    await expectLater(
      api.emptyTrash(
        server: Uri.parse('https://example.test'),
        token: 'fixture',
      ),
      throwsA(isA<ApiException>().having((e) => e.code, 'code', 'saveFailed')),
    );
  });
}
