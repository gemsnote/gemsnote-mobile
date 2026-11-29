import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:gemsnote/core/api/api2_client.dart';
import 'package:gemsnote/core/api/api_exception.dart';
import 'package:gemsnote/domain/models/account.dart';
import 'package:gemsnote/domain/models/note.dart';
import 'package:gemsnote/l10n/app_strings.dart';
import 'package:gemsnote/repositories/auth_repository.dart';
import 'package:gemsnote/services/ai_channel.dart';
import 'package:gemsnote/ui/ai_assistant_page.dart';
import 'package:gemsnote/ui/note_editor_page.dart';

class AiUiRepository implements AuthRepository {
  AiUiRepository(this.note, this.session);
  final Note note;
  final StoredSession session;
  int approvals = 0, preparations = 0;
  bool offline = false;
  AiJson? run;
  AiJson? scopeRequest;
  bool? includeRequest;
  final profile = '507f1f77bcf86cd799439014',
      sessionId = '507f1f77bcf86cd799439015',
      runId = '507f1f77bcf86cd799439016';
  @override
  Future<AiChannel> openAI(StoredSession ignored) async {
    final api = Api2Client(
      httpClient: MockClient((r) async {
        if (offline) throw http.ClientException("fixture offline");
        Object response = {'Ok': true};
        switch (r.url.path) {
          case '/api2/ai/current-note':
            expect(r.url.queryParameters['noteId'], note.noteId);
            response = {
              'Ok': true,
              'contentDigest': 'a' * 64,
              'Note': {
                'noteId': note.noteId,
                'usn': note.usn,
                'content': note.content,
                'markdown': note.isMarkdown,
              },
            };
          case '/api2/ai/capabilities':
            response = {
              'Ok': true,
              'AI': {
                'Configured': true,
                'Available': true,
                'Tools': ['propose_note_transfer'],
              },
            };
          case '/api2/ai/profiles':
            response = {
              'Ok': true,
              'Profiles': [
                {
                  'id': profile,
                  'label': 'Fixture',
                  'model': 'fixture',
                  'version': 1,
                  'default': true,
                  'baseUrl': 'https://model.example/v1',
                },
              ],
            };
          case '/api2/ai/sessions':
            if (r.method == 'POST') {
              scopeRequest = Map<String, Object?>.from(
                jsonDecode(r.body)['scope'] as Map,
              );
            }
            response = r.method == 'GET'
                ? {
                    'Sessions':
                        run != null &&
                            [
                              'queued',
                              'running',
                              'awaiting_approval',
                            ].contains(run!['status'])
                        ? [
                            {
                              'id': sessionId,
                              'profileId': profile,
                              'profileVersion': 1,
                              'activeRunId': runId,
                              'scope': scopeRequest,
                            },
                          ]
                        : [],
                  }
                : {
                    'Session': {'id': sessionId},
                  };
          case '/api2/ai/notebooks':
            response = {
              'Ok': true,
              'Items': [
                {
                  'id': '507f1f77bcf86cd799439013',
                  'title': 'Authorized source',
                  'parentId': '',
                },
              ],
              'nextCursor': '',
              'hasMore': false,
            };
          case '/api2/ai/shared-notes':
            response = {
              'Ok': true,
              'Items': [
                {
                  'id': '507f1f77bcf86cd799439019',
                  'title': 'Shared reference',
                  'ownerId': '507f1f77bcf86cd799439020',
                  'ownerName': 'Other author',
                },
              ],
              'nextCursor': '',
              'hasMore': false,
            };
          default:
            if (r.url.path.endsWith('/runs')) {
              if (r.method == 'GET') {
                return http.Response(
                  jsonEncode({
                    'Runs': [run],
                  }),
                  200,
                );
              }
              expect(jsonDecode(r.body)['usn'], 7);
              includeRequest = jsonDecode(r.body)['includeContent'] == true;
              run = {
                'id': runId,
                'noteId': note.noteId,
                'sessionId': sessionId,
                'status': 'queued',
                'message': 'Improve',
                'answer': '',
                'snapshot': {
                  'title': note.title,
                  'content': note.content,
                  'tags': note.tags,
                  'usn': 7,
                },
                'proposalDigest': 'a' * 64,
              };
              response = {'Run': run};
            } else if (r.url.path.endsWith('/events')) {
              run = {
                ...run!,
                'status': 'awaiting_approval',
                'answer': 'Review <img src=x>',
                'proposalStatus': 'pending',
                'proposal': {
                  'title': 'AI title',
                  'content': 'AI body',
                  'tags': ['AI'],
                },
              };
              return http.Response.bytes(
                utf8.encode(
                  'id: 1-0\nevent: delta\ndata: {"text":"Review <img src=x>"}\n\nevent: snapshot\ndata: ${jsonEncode(run)}\n\nevent: end\ndata: {}\n\n',
                ),
                200,
                headers: {'content-type': 'text/event-stream'},
              );
            } else if (r.url.path.endsWith('/cancel') ||
                r.url.path.endsWith('/reject')) {
              run = {...run!, 'status': 'cancelled'};
              response = {'Run': run};
            }
        }
        return http.Response(
          jsonEncode(response),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
    return AiChannel(
      api: api,
      account: session.account,
      token: session.token,
      validate: () async {},
      prepareNote: (_) async {
        preparations++;
        return note;
      },
      approveRun: (value) async {
        if (offline) throw const ApiException('networkUnavailable');
        approvals++;
        return {
          ...value,
          'status': 'completed',
          'proposalStatus': 'approved',
          'resultUsn': 8,
        };
      },
      onClose: () {},
    );
  }

  @override
  Future<Note?> searchableNote(String account, String id) async =>
      id == note.noteId ? note : null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets(
    'offline disables sends and reconnect does not retry a paid run',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final note = Note.fromJson({
        'NoteId': '507f1f77bcf86cd799439011',
        'UserId': 'owner',
        'Title': 'Original',
        'Content': 'Body',
        'Tags': [],
        'Usn': 7,
        'IsMarkdown': true,
      });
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
      final repository = AiUiRepository(note, session);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: const [AppStrings.delegate],
          home: AiAssistantPage(
            repository: repository,
            session: session,
            note: note,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField).last,
        'Retain this message',
      );
      repository.offline = true;
      await tester.tap(find.byIcon(Icons.send));
      await tester.pumpAndSettle();
      expect(repository.run, isNull);
      expect(repository.preparations, 1);
      expect(find.text('Retain this message'), findsOneWidget);
      final sender = find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'Send',
      );
      expect(tester.widget<IconButton>(sender).onPressed, isNull);
      repository.offline = false;
      await tester.tap(find.text('Retry connection'));
      await tester.pumpAndSettle();
      expect(tester.widget<IconButton>(sender).onPressed, isNotNull);
      expect(repository.preparations, 1);
      expect(repository.run, isNull);
      expect(find.text('Retain this message'), findsOneWidget);
      await tester.tap(sender);
      await tester.pumpAndSettle();
      expect(repository.preparations, 2);
      expect(repository.run?['status'], 'awaiting_approval');
      final approve = find.widgetWithText(FilledButton, 'Accept and save');
      repository.offline = true;
      await tester.scrollUntilVisible(
        approve,
        120,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.tap(approve);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(approve).onPressed, isNull);
      expect(repository.approvals, 0);
      repository.offline = false;
      await tester.tap(find.text('Retry connection'));
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(approve).onPressed, isNotNull);
      expect(repository.approvals, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
  testWidgets(
    'selected source is explicit and disables whole-body authorization',
    (tester) async {
      final note = Note.fromJson({
        'NoteId': '507f1f77bcf86cd799439011',
        'UserId': 'owner',
        'Title': 'Original',
        'Content': 'a😀字b',
        'Tags': [],
        'Usn': 7,
        'IsMarkdown': true,
      });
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
      final repository = AiUiRepository(note, session);
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: const [AppStrings.delegate],
          home: AiAssistantPage(
            repository: repository,
            session: session,
            note: note,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Select a source passage'));
      await tester.pumpAndSettle();
      expect(
        find.byType(AlertDialog),
        findsOneWidget,
        reason: tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .join('\n'),
      );
      final field = tester.widget<TextField>(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextField),
        ),
      );
      field.controller!.selection = const TextSelection(
        baseOffset: 1,
        extentOffset: 4,
      );
      await tester.pump();
      await tester.tap(find.text('Use this passage'));
      await tester.pumpAndSettle();
      final whole = tester.widget<CheckboxListTile>(
        find.widgetWithText(CheckboxListTile, 'Include current note content'),
      );
      expect(whole.onChanged, isNull);
      expect(whole.value, isFalse);
      await tester.enterText(
        find.byType(TextField).last,
        'Improve selected passage',
      );
      await tester.tap(find.byIcon(Icons.send));
      await tester.pumpAndSettle();
      expect(repository.scopeRequest?['selection'], {
        'usn': 7,
        'contentDigest': 'a' * 64,
        'start': 1,
        'end': 3,
        'mode': 'reference',
      });
      expect(repository.includeRequest, isFalse);
      expect(repository.preparations, 2);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
  testWidgets('transfer confirmation shows the target and reader changes', (
    tester,
  ) async {
    final note = Note.fromJson({
      'NoteId': '507f1f77bcf86cd799439011',
      'UserId': 'owner',
      'Title': 'Original',
      'Content': 'Body',
      'Tags': [],
      'Usn': 7,
      'IsMarkdown': true,
    });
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
    final repository = AiUiRepository(note, session);
    repository.scopeRequest = {
      'notebookIds': ['507f1f77bcf86cd799439013'],
      'includeContent': false,
      'allowTransfers': true,
    };
    repository.run = {
      'id': repository.runId,
      'sessionId': repository.sessionId,
      'noteId': note.noteId,
      'status': 'awaiting_approval',
      'proposalStatus': 'pending',
      'proposalDigest': 'a' * 64,
      'message': 'Copy this note',
      'snapshot': {
        'title': note.title,
        'content': note.content,
        'tags': [],
        'usn': 7,
      },
      'proposal': {
        'title': '',
        'content': '',
        'tags': null,
        'transfer': {
          'operation': 'copy',
          'source': {
            'noteId': note.noteId,
            'title': note.title,
            'markdown': true,
          },
          'sourceNotebook': {'title': 'Source book'},
          'targetNotebook': {'title': 'Target book'},
          'totalBytes': 12,
          'attachments': [
            {'title': 'Report', 'size': 12},
          ],
          'access': {
            'before': [
              {'userId': 'alice', 'username': 'Alice'},
            ],
            'after': [
              {'userId': 'bob', 'username': 'Bob'},
            ],
          },
        },
      },
    };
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
        home: AiAssistantPage(
          repository: repository,
          session: session,
          note: note,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('待确认的复制'), findsOneWidget);
    expect(find.text('目标笔记本：Target book'), findsOneWidget);
    expect(find.textContaining('Alice'), findsOneWidget);
    expect(find.textContaining('Bob'), findsOneWidget);
    expect(repository.approvals, 0);
    final approve = find.widgetWithText(FilledButton, '确认复制');
    await tester.scrollUntilVisible(
      approve,
      150,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(approve);
    await tester.pumpAndSettle();
    expect(repository.approvals, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
  testWidgets(
    'mobile AI requires explicit approval and displays model output as text',
    (tester) async {
      final note = Note.fromJson({
        'NoteId': '507f1f77bcf86cd799439011',
        'UserId': 'owner',
        'Title': 'Original',
        'Content': 'Body',
        'Tags': [],
        'Usn': 7,
        'IsMarkdown': true,
      });
      final session = StoredSession(
        account: Account(
          userId: 'owner',
          server: Uri.parse('https://notes.example/'),
          username: 'owner',
          email: '',
          logo: '',
        ),
        token: 'fixture',
      );
      final repository = AiUiRepository(note, session);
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
          home: AiAssistantPage(
            repository: repository,
            session: session,
            note: note,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('其他笔记本授权（0/10）'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Authorized source'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Shared reference · Other author'));
      await tester.tap(find.text('Shared reference · Other author'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('允许发送所选笔记本和共享笔记的正文'));
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Improve');
      await tester.tap(find.byTooltip('发送'));
      await tester.pumpAndSettle();
      expect(find.text('待确认的修改'), findsOneWidget);
      expect(repository.preparations, 1);
      expect(repository.scopeRequest, {
        'notebookIds': ['507f1f77bcf86cd799439013'],
        'sharedNoteIds': ['507f1f77bcf86cd799439019'],
        'includeContent': true,
      });
      expect(repository.approvals, 0);
      expect(find.text('Review <img src=x>'), findsOneWidget);
      final approveButton = find.ancestor(
        of: find.text('接受并保存'),
        matching: find.byType(FilledButton),
      );
      await tester.scrollUntilVisible(
        approveButton,
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(approveButton);
      await tester.pumpAndSettle();
      expect(repository.approvals, 1);
      expect(find.text('已保存至服务端'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
  for (final initialOffline in [false, true]) {
    testWidgets(
      'active task restores without a new request (initial offline: $initialOffline)',
      (tester) async {
        final note = Note.fromJson({
          'NoteId': '507f1f77bcf86cd799439011',
          'UserId': 'owner',
          'Title': 'Original',
          'Content': 'Body',
          'Tags': [],
          'Usn': 7,
          'IsMarkdown': true,
        });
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
        final repository = AiUiRepository(note, session);
        repository.offline = initialOffline;
        repository.scopeRequest = {
          'notebookIds': ['507f1f77bcf86cd799439013'],
          'sharedNoteIds': ['507f1f77bcf86cd799439019'],
          'includeContent': true,
          'selection': {
            'usn': 7,
            'contentDigest': 'a' * 64,
            'start': 0,
            'end': 4,
            'mode': 'reference',
          },
        };
        repository.run = {
          'id': repository.runId,
          'sessionId': repository.sessionId,
          'noteId': note.noteId,
          'status': 'awaiting_approval',
          'proposalStatus': 'pending',
          'message': 'Restored scoped request',
          'answer': 'Existing draft',
          'snapshot': {
            'title': 'Original',
            'content': 'Body',
            'tags': [],
            'usn': 7,
          },
          'proposal': {
            'title': 'Draft title',
            'content': 'Draft body',
            'tags': [],
          },
          'proposalDigest': 'a' * 64,
        };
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
            home: AiAssistantPage(
              repository: repository,
              session: session,
              note: note,
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (initialOffline) {
          expect(find.text('Restored scoped request'), findsNothing);
          repository.offline = false;
          await tester.tap(find.text('重试连接'));
          await tester.pumpAndSettle();
        }
        expect(find.text('Restored scoped request'), findsOneWidget);
        expect(find.text('待确认的修改'), findsOneWidget);
        expect(find.text('额外授权：2 项，允许正文'), findsOneWidget);
        expect(find.text('共享上下文：1 篇，仅只读参考'), findsOneWidget);
        expect(find.text('选区仅作参考'), findsOneWidget);
        expect(
          tester
              .widget<CheckboxListTile>(
                find.widgetWithText(CheckboxListTile, '包含当前笔记正文'),
              )
              .value,
          isFalse,
        );
        expect(find.byTooltip('其他笔记本授权（2/10）'), findsOneWidget);
        expect(repository.preparations, 0);
        expect(repository.approvals, 0);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
    );
  }
  testWidgets(
    'rich proposal shows literal structured changes and preserves format',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 1900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final note = Note.fromJson({
        'NoteId': '507f1f77bcf86cd799439011',
        'UserId': 'owner',
        'Title': 'Rich title',
        'Content': "<p class='keep'>Original rich text</p>",
        'Tags': [],
        'Usn': 7,
        'IsMarkdown': false,
      });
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
      final repository = AiUiRepository(note, session);
      repository.run = {
        'id': repository.runId,
        'sessionId': repository.sessionId,
        'noteId': note.noteId,
        'status': 'awaiting_approval',
        'proposalStatus': 'pending',
        'proposalDigest': 'a' * 64,
        'message': 'Review rich text',
        'answer': 'Structured proposal',
        'snapshot': {
          'title': note.title,
          'content': note.content,
          'tags': [],
          'usn': 7,
        },
        'proposal': {
          'title': note.title,
          'content': "<p class='keep'>Reviewed &lt;literal&gt;</p><p>Appended paragraph</p>",
          'tags': [],
          'richTextChanges': [
            {
              'operation': 'replaceText',
              'nodeId': "rt_${'a' * 24}",
              'before': 'Original rich text',
              'after': 'Reviewed <literal>',
            },
            {
              'operation': 'appendBlock',
              'nodeId': "rt_${'b' * 24}",
              'kind': 'paragraph',
              'before': '',
              'after': 'Appended paragraph',
            },
          ],
        },
      };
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
          home: AiAssistantPage(
            repository: repository,
            session: session,
            note: note,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('待确认的修改'), findsOneWidget);
      expect(find.text('Original rich text'), findsOneWidget);
      expect(find.text('Reviewed <literal>'), findsOneWidget);
      expect(find.text('Appended paragraph'), findsOneWidget);
      expect(find.text(note.content), findsNothing);
      expect(repository.approvals, 0);
      await tester.ensureVisible(find.text('接受并保存'));
      await tester.tap(find.text('接受并保存'));
      await tester.pumpAndSettle();
      expect(repository.approvals, 1);
      expect(note.isMarkdown, isFalse);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
  testWidgets('editor flushes pending text before opening AI', (tester) async {
    final calls = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: NoteEditorPage(
          note: Note.fromJson({
            'NoteId': 'note',
            'Title': 'Title',
            'Content': 'Old',
            'IsMarkdown': true,
          }),
          saveText: (title, content) async {
            calls.add('save:$content');
          },
          onAI: (note) async {
            calls.add('ai:${note.content}');
            return false;
          },
        ),
      ),
    );
    await tester.enterText(find.byType(TextField).last, 'Fresh unsaved text');
    await tester.tap(find.byTooltip('AI 助手'));
    await tester.pumpAndSettle();
    expect(calls, ['save:Fresh unsaved text', 'ai:Fresh unsaved text']);
    await tester.pumpWidget(const SizedBox());
  });
}
