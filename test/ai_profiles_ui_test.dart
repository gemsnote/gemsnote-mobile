import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gemsnote/core/api/api2_client.dart';
import 'package:gemsnote/domain/models/account.dart';
import 'package:gemsnote/l10n/app_strings.dart';
import 'package:gemsnote/repositories/auth_repository.dart';
import 'package:gemsnote/services/ai_channel.dart';
import 'package:gemsnote/ui/ai_profiles_page.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

class _ProfilesRepository implements AuthRepository {
  AiJson? saved;
  AiJson? edited;
  static const profileId = '507f1f77bcf86cd799439014';
  final session = StoredSession(
    account: Account(
      userId: 'owner',
      server: Uri.parse('https://notes.example'),
      username: 'owner',
      email: '',
      logo: '',
    ),
    token: 'fixture',
  );
  @override
  Future<AiChannel> openAI(StoredSession ignored) async => AiChannel(
    api: Api2Client(
      httpClient: MockClient((request) async {
        expect(request.url.queryParameters.containsKey('token'), isFalse);
        expect(request.headers['authorization'], 'Bearer fixture');
        Object result;
        if (request.url.path == '/api2/ai/capabilities') {
          result = {
            'Ok': true,
            'AI': {
              'Configured': true,
              'Available': false,
              'ProxyConfigured': true,
              'Protocols': [
                {
                  'id': 'openai-chat',
                  'label': 'OpenAI Chat Completions',
                  'defaultBaseUrl': 'https://api.openai.com/v1',
                  'reasoningLevels': ['default'],
                  'reasoningRules': [
                    {
                      'pattern': r'^gpt-5-mini$',
                      'reasoningLevels': [
                        'default',
                        'minimal',
                        'low',
                        'medium',
                        'high',
                      ],
                    },
                  ],
                  'models': [
                    {
                      'id': 'gpt-6-luna',
                      'reasoningLevels': [
                        'default',
                        'none',
                        'low',
                        'medium',
                        'high',
                        'xhigh',
                        'max',
                      ],
                    },
                    {
                      'id': 'gpt-5.4',
                      'reasoningLevels': [
                        'default',
                        'none',
                        'low',
                        'medium',
                        'high',
                        'xhigh',
                      ],
                      'source': 'https://developers.openai.com/api/docs/models/gpt-5.4',
                    },
                  ],
                },
                {
                  'id': 'anthropic-messages',
                  'label': 'Anthropic Messages',
                  'defaultBaseUrl': 'https://api.anthropic.com/v1',
                  'reasoningLevels': ['off'],
                  'models': [
                    {
                      'id': 'claude-sonnet-5',
                      'reasoningLevels': [
                        'off',
                        'default',
                        'low',
                        'medium',
                        'high',
                        'xhigh',
                        'max',
                      ],
                      'source': 'https://platform.claude.com/docs/en/build-with-claude/effort',
                    },
                    {
                      'id': 'claude-opus-5-5',
                      'reasoningLevels': [
                        'default',
                        'low',
                        'medium',
                        'high',
                        'xhigh',
                        'max',
                      ],
                      'source': 'https://platform.claude.com/docs/en/build-with-claude/effort',
                    },
                  ],
                },
              ],
            },
          };
        } else if (request.url.path == '/api2/ai/profiles/$profileId') {
          expect(request.method, 'PATCH');
          edited = jsonDecode(request.body) as AiJson;
          result = {'Ok': true};
        } else {
          expect(request.url.path, '/api2/ai/profiles');
          if (request.method == 'POST') {
            saved = jsonDecode(request.body) as AiJson;
          }
          result = {
            'Ok': true,
            'Profiles': [
              if (saved != null)
                {
                  for (final entry in saved!.entries)
                    if (entry.key != 'apiKey') entry.key: entry.value,
                  ...?edited,
                  'id': profileId,
                  'version': 1,
                },
            ],
          };
        }
        return http.Response(
          jsonEncode(result),
          200,
          headers: {'content-type': 'application/json'},
        );
      }),
    ),
    account: session.account,
    token: session.token,
    validate: () async {},
    prepareNote: (_) async => throw StateError('not part of configuration'),
    approveRun: (_) async => throw StateError('not part of configuration'),
    onClose: () {},
  );
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets(
    'documented model controls available efforts and submitted value',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = _ProfilesRepository();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: const [AppStrings.delegate],
          home: AiProfilesPage(
            repository: repository,
            session: repository.session,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Model default'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Model ID'),
        'openai/gpt-5-mini-2025-08-07',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Model default'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Minimal').last);
      await tester.pumpAndSettle();
      expect(find.text('Minimal'), findsOneWidget);
      await tester.tap(find.text('Choose a documented model'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('gpt-5.4').last);
      await tester.pumpAndSettle();
      expect(find.text('gpt-5.4'), findsOneWidget);
      await tester.tap(find.text('Model default'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Extra high').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Model ID'),
        'unverified-alias',
      );
      await tester.pumpAndSettle();
      expect(find.text('Model default'), findsOneWidget);
      expect(find.text('Extra high'), findsNothing);
      await tester.enterText(
        find.widgetWithText(TextField, 'Model ID'),
        'gpt-5.4',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Model default'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('High').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Title / name'),
        'Reasoning profile',
      );
      final quotas = {
        'Daily model requests': '2500',
        'Concurrent model requests': '20',
        'Model requests per task': '200',
        'Model request timeout (seconds)': '900',
        'Maximum output tokens per request': '8192',
      };
      await tester.ensureVisible(
        find.text('Runtime limits (this configuration only)'),
      );
      await tester.tap(find.text('Runtime limits (this configuration only)'));
      await tester.pumpAndSettle();
      for (final entry in quotas.entries) {
        final field = find.widgetWithText(TextField, entry.key);
        await tester.ensureVisible(field);
        await tester.enterText(field, entry.value);
      }
      await tester.enterText(
        find.widgetWithText(TextField, 'API key'),
        'fixture-key',
      );
      await tester.ensureVisible(find.text('Save configuration'));
      await tester.tap(find.text('Save configuration'));
      await tester.pumpAndSettle();
      expect(repository.saved?['apiStyle'], 'openai-chat');
      expect(repository.saved?['model'], 'gpt-5.4');
      expect(repository.saved?['reasoning'], 'high');
      expect(repository.saved?['useProxy'], false);
      expect(repository.saved?['limits'], {
        'dailyRequests': 2500,
        'concurrentRequests': 20,
        'maxRounds': 200,
        'timeoutSeconds': 900,
        'maxOutputTokens': 8192,
      });
      expect(find.text('fixture-key'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
  testWidgets(
    'Luna supports Off and the server proxy can be enabled and edited',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = _ProfilesRepository();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: const [AppStrings.delegate],
          home: AiProfilesPage(
            repository: repository,
            session: repository.session,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Choose a documented model'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('gpt-6-luna').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Model default'));
      await tester.pumpAndSettle();
      expect(find.text('Maximum'), findsOneWidget);
      await tester.tap(find.text('Off').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Title / name'),
        'Luna profile',
      );
      final useProxy = find.widgetWithText(SwitchListTile, 'Use server proxy');
      await tester.tap(useProxy);
      await tester.tap(find.text('Save configuration'));
      await tester.pumpAndSettle();
      expect(repository.saved?['model'], 'gpt-6-luna');
      expect(repository.saved?['reasoning'], 'none');
      expect(repository.saved?['useProxy'], true);

      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit').last);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(useProxy).value, true);
      await tester.tap(useProxy);
      await tester.tap(find.text('Save configuration'));
      await tester.pumpAndSettle();
      expect(repository.edited?['useProxy'], false);
      expect(repository.edited?['version'], 1);
    },
  );
  testWidgets(
    'adaptive model exposes maximum and cannot disable required thinking',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = _ProfilesRepository();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: const [AppStrings.delegate],
          home: AiProfilesPage(
            repository: repository,
            session: repository.session,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('OpenAI Chat Completions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Anthropic Messages').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Model ID'),
        'claude-opus-5-5',
      );
      await tester.pumpAndSettle();
      expect(find.text('Model default'), findsOneWidget);
      await tester.tap(find.text('Model default'));
      await tester.pumpAndSettle();
      expect(find.text('Off'), findsNothing);
      await tester.tap(find.text('Maximum').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Title / name'),
        'Adaptive profile',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'API key'),
        'fixture-key',
      );
      await tester.ensureVisible(find.text('Save configuration'));
      await tester.tap(find.text('Save configuration'));
      await tester.pumpAndSettle();
      expect(repository.saved?['model'], 'claude-opus-5-5');
      expect(repository.saved?['reasoning'], 'max');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
  testWidgets(
    'model configuration uses server protocols and clears submitted key',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final repository = _ProfilesRepository();
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: const [AppStrings.delegate],
          home: AiProfilesPage(
            repository: repository,
            session: repository.session,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('OpenAI Chat Completions'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Anthropic Messages').last);
      await tester.pumpAndSettle();
      expect(find.text('https://api.anthropic.com/v1'), findsOneWidget);
      expect(find.text('Off'), findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Title / name'),
        'My native profile',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Model ID'),
        'user-configured-model',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'API key'),
        'never-persist-this-key',
      );
      await tester.ensureVisible(find.text('Save configuration'));
      await tester.tap(find.text('Save configuration'));
      await tester.pumpAndSettle();
      expect(repository.saved?['limits'], {
        'dailyRequests': 0,
        'concurrentRequests': 0,
        'maxRounds': 0,
        'timeoutSeconds': 0,
        'maxOutputTokens': 0,
      });
      expect(repository.saved?['apiStyle'], 'anthropic-messages');
      expect(repository.saved?['reasoning'], 'off');
      expect(repository.saved?['baseUrl'], 'https://api.anthropic.com/v1');
      expect(repository.saved?['model'], 'user-configured-model');
      expect(repository.saved?['apiKey'], 'never-persist-this-key');
      expect(find.text('never-persist-this-key'), findsNothing);
      expect(find.text('OpenAI Chat Completions'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
}
