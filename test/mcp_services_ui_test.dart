import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:gemsnote/core/api/api2_client.dart';
import 'package:gemsnote/domain/models/account.dart';
import 'package:gemsnote/l10n/app_strings.dart';
import 'package:gemsnote/repositories/auth_repository.dart';
import 'package:gemsnote/services/ai_channel.dart';
import 'package:gemsnote/ui/mcp_services_page.dart';

class McpUiRepository implements AuthRepository {
  McpUiRepository(this.personal);
  final bool personal;
  bool enabled = false;
  final requests = <http.Request>[];
  final session = StoredSession(
    account: Account(
      userId: 'owner',
      server: Uri.parse('https://fixture.test'),
      username: 'owner',
      email: '',
      logo: '',
    ),
    token: 'fixture-token',
  );
  @override
  Future<AiChannel> openAI(StoredSession session) async => AiChannel(
    api: Api2Client(
      httpClient: MockClient((r) async {
        requests.add(r);
        expect(r.headers['Authorization'], 'Bearer fixture-token');
        Map<String, Object?> result = {};
        if (r.url.path == '/api2/ai/capabilities') {
          result = {
            'MCP': {'Configured': true},
          };
        }
        if (r.url.path == '/api2/mcp/services') {
          result = {
            'Services': [
              {
                'service': {
                  'id': '507f1f77bcf86cd799439011',
                  'name': 'UI fixture',
                  'mode': personal ? 'personal' : 'public',
                  'version': 1,
                  'enabled': true,
                  'credentialLabel': 'Token',
                },
                'enabled': enabled,
                'selected': enabled,
                'needsCredential': personal && !enabled,
                'hasCredential': personal && enabled,
              },
            ],
          };
        }
        if (r.method == 'PUT') {
          final body = jsonDecode(r.body) as Map;
          expect(body['credential'], personal ? 'synthetic-only' : null);
          enabled = body['enabled'] == true;
        }
        return http.Response(jsonEncode({'Ok': true, ...result}), 200);
      }),
    ),
    account: session.account,
    token: session.token,
    validate: () async {},
    prepareNote: (_) async => throw UnimplementedError(),
    approveRun: (_) async => throw UnimplementedError(),
    onClose: () {},
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  for (final personal in [false, true]) {
    testWidgets(
      'MCP account ${personal ? 'personal verification' : 'public direct enable'} sends scoped JSON',
      (tester) async {
        final repo = McpUiRepository(personal);
        await tester.pumpWidget(
          MaterialApp(
            locale: const Locale('zh'),
            supportedLocales: const [Locale('zh'), Locale('en')],
            localizationsDelegates: const [
              AppStrings.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: McpServicesPage(repository: repo, session: repo.session),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('UI fixture'), findsOneWidget);
        await tester.tap(find.text('启用'));
        await tester.pumpAndSettle();
        if (personal) {
          expect(find.byType(AlertDialog), findsOneWidget);
          await tester.enterText(find.byType(TextField), 'synthetic-only');
          await tester.tap(find.text('验证并启用'));
          await tester.pumpAndSettle();
        }
        expect(repo.enabled, true);
        expect(find.text('已启用'), findsOneWidget);
        expect(find.byType(TextField), findsNothing);
        expect(repo.requests.where((r) => r.method == 'PUT').length, 1);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
