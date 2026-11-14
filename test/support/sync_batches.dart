import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// Fixtures store bodies alongside metadata for convenience. Expose them via
// the same separate, ID-addressed read contract as the real server.
MockClient syncMockClient(
  Future<http.Response> Function(http.Request) handler,
) {
  final records = <String, Map<String, dynamic>>{};
  return MockClient((request) async {
    if (request.url.path.endsWith('/getNoteContents')) {
      final ids = (jsonDecode(request.body) as Map)['noteIds'] as List;
      final notes = [
        for (final id in ids)
          if (records.containsKey(id)) {'Content': '', ...records[id]!},
      ];
      return http.Response(jsonEncode(notes), 200);
    }
    final response = await handler(request);
    if (request.url.path.endsWith('/getSyncNotes') &&
        response.statusCode == 200) {
      final value = jsonDecode(response.body);
      if (value is List) {
        for (final item in value) {
          if (item is Map && item['NoteId'] is String) {
            records[item['NoteId'] as String] = Map<String, dynamic>.from(item);
          }
        }
      }
    }
    return response;
  });
}
