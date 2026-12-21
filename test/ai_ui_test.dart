import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:gemsnote/core/api/api2_client.dart';
import 'package:gemsnote/domain/models/account.dart';
import 'package:gemsnote/domain/models/note.dart';
import 'package:gemsnote/domain/models/notebook.dart';
import 'package:gemsnote/l10n/app_strings.dart';
import 'package:gemsnote/repositories/auth_repository.dart';
import 'package:gemsnote/services/ai_channel.dart';
import 'package:gemsnote/services/ai_client_harness.dart';
import 'package:gemsnote/ui/ai_assistant_page.dart';

class AiUiRepository implements AuthRepository {
  AiUiRepository({bool private = false})
    : note = Note.fromJson({
        'NoteId': id,
        'UserId': 'owner',
        'NotebookId': 'book',
        'Title': 'Original',
        'Content': 'original body',
        'Tags': [],
        'Usn': 7,
        'IsMarkdown': true,
        'IsPrivate': private,
      });
  static const id = '507f1f77bcf86cd799439011';
  Note note;
  int saves = 0;
  bool offline = false;
  bool replyWithoutTools = false;
  String? conversationCache;
  String? requestedNoteId;
  Completer<void>? historyGate;
  final conversations = <String, AiJson>{};
  @override
  Future<String?> readAIConversations(StoredSession _) async =>
      conversationCache;
  @override
  Future<void> writeAIConversations(StoredSession _, String value) async {
    conversationCache = value;
  }

  final paths = <String>[], payloads = <AiJson>[];
  final session = StoredSession(
    account: Account(
      userId: 'owner',
      server: Uri.parse('https://fixture.test'),
      username: 'owner',
      email: '',
      logo: '',
    ),
    token: 'fixture',
  );
  @override
  Future<AiChannel> openAI(StoredSession _) async => AiChannel(
    api: Api2Client(
      httpClient: MockClient((r) async {
        paths.add(r.url.path);
        if (offline) throw http.ClientException('offline');
        Object result;
        if (r.url.path == '/api2/ai/client-sessions') {
          if (r.method == 'POST') {
            final body = AiChannel.object(jsonDecode(r.body));
            conversations[body['id'] as String] = body;
            result = {'Ok': true};
          } else {
            requestedNoteId = r.url.queryParameters['noteId'];
            await historyGate?.future;
            result = {'Ok': true, 'Sessions': conversations.values.toList()};
          }
        } else if (r.url.path.startsWith('/api2/ai/client-sessions/') &&
            r.method == 'DELETE') {
          conversations.remove(r.url.path.split('/').last);
          result = {'Ok': true};
        } else if (r.url.path == '/api2/ai/capabilities') {
          result = {
            'AI': {'Configured': true},
            'MCP': {'Configured': false},
          };
        } else if (r.url.path == '/api2/ai/profiles') {
          result = {
            'Profiles': [
              {
                'id': '507f1f77bcf86cd799439014',
                'label': 'Fixture',
                'model': 'fixture',
                'version': 1,
                'default': true,
              },
              {
                'id': '507f1f77bcf86cd799439015',
                'label': 'Second',
                'model': 'other',
                'version': 2,
              },
            ],
          };
        } else {
          expect(r.url.path, '/api2/ai/proxy');
          expect(r.method, 'POST');
          final payload = AiChannel.object(jsonDecode(r.body));
          payloads.add(payload);
          final step = (payload['messages'] as List)
              .where((m) => m['role'] == 'tool')
              .length;
          final failed = (payload['messages'] as List)
              .where((m) => m['role'] == 'tool')
              .any((m) => jsonDecode(m['content'])['error'] != null);
          final tool = replyWithoutTools
              ? null
              : step == 0
              ? {
                  'name': 'read_note',
                  'arguments': jsonEncode({'noteId': id}),
                }
              : step == 1 && !failed
              ? {
                  'name': 'edit_note',
                  'arguments': jsonEncode({
                    'noteId': id,
                    'oldText': 'original body',
                    'newText': 'updated body',
                  }),
                }
              : null;
          result = {
            'Result': {
              'message': {
                'role': 'assistant',
                'content': tool == null ? 'Harness completed' : '',
                if (tool != null)
                  'tool_calls': [
                    {'id': 'call$step', 'type': 'function', 'function': tool},
                  ],
              },
            },
          };
        }
        return http.Response(
          jsonEncode(result),
          200,
          headers: {'Content-Type': 'application/json'},
        );
      }),
    ),
    account: session.account,
    token: session.token,
    validate: () async {},
    prepareNote: (_) async => throw StateError('old preparation must not run'),
    approveRun: (_) async => throw StateError('old approval must not run'),
    onClose: () {},
  );
  @override
  Future<Note> clientAINote(StoredSession _, String id) async => note;
  @override
  Future<List<Notebook>> notebooks(String _) async => [
    Notebook.fromJson({'NotebookId': 'book', 'Title': 'Book'}),
  ];
  @override
  Future<List<Note>> noteSummaries(
    String _, {
    String? notebookId,
    bool starredOnly = false,
    bool trashOnly = false,
  }) async => [note];
  @override
  Future<void> saveClientAI(StoredSession _, Note before, Note after) async {
    expect(before.content, note.content);
    saves++;
    note = after;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> pumpUntil(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 50 && !ready(); i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(ready(), true);
}

void main() {
  Future<AiUiRepository> open(
    WidgetTester tester, {
    bool private = false,
    AiUiRepository? repository,
    ValueNotifier<Note?>? currentNote,
    bool settle = true,
  }) async {
    final repo = repository ?? AiUiRepository(private: private);
    tester.view.physicalSize = const Size(412, 915);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    Widget assistant(Note? note) =>
        AiAssistantPage(repository: repo, session: repo.session, note: note);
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
        home: currentNote == null
            ? assistant(repo.note)
            : ValueListenableBuilder(
                valueListenable: currentNote,
                builder: (_, note, _) => assistant(note),
              ),
      ),
    );
    if (settle) await tester.pumpAndSettle();
    return repo;
  }

  Future<void> send(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField).last, text);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
  }

  testWidgets('loads account dialogue and authorization with an empty cache', (
    tester,
  ) async {
    final repo = AiUiRepository();
    const id = '507f1f77bcf86cd799439019';
    repo.conversations[id] = {
      'id': id,
      'noteId': AiUiRepository.id,
      'title': 'From another device',
      'snapshot': jsonEncode({
        'state': {'messages': []},
        'messages': [
          {'role': 'user', 'text': 'Saved question'},
          {'role': 'mcp', 'text': 'MCP activity'},
          {'role': 'assistant', 'text': 'Saved answer'},
        ],
        'mode': 'read',
      }),
    };
    final historyGate = repo.historyGate = Completer<void>();
    await open(tester, repository: repo, settle: false);
    await pumpUntil(tester, () => repo.requestedNoteId != null);
    expect(find.text('正在加载…'), findsOneWidget);
    expect(find.text('Saved question'), findsNothing);
    expect(
      tester.widget<TextField>(find.byType(TextField).last).enabled,
      false,
    );
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('正在加载…'), findsOneWidget);
    historyGate.complete();
    await tester.pumpAndSettle();
    expect(find.text('正在加载…'), findsNothing);
    expect(tester.widget<TextField>(find.byType(TextField).last).enabled, true);
    expect(find.text('Saved question'), findsOneWidget);
    expect(find.text('Saved answer'), findsOneWidget);
    expect(find.text('MCP activity'), findsNothing);
    expect(
      tester
          .widget<DropdownButton<AiAuthorization>>(
            find.byType(DropdownButton<AiAuthorization>),
          )
          .value,
      AiAuthorization.read,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('opening from a note restores its own account conversation', (
    tester,
  ) async {
    final repo = AiUiRepository();
    final original = repo.note;
    final other = original.copyWith(
      noteId: '507f1f77bcf86cd799439012',
      title: 'Other note',
    );
    final third = original.copyWith(
      noteId: '507f1f77bcf86cd799439013',
      title: 'Unlinked note',
    );
    const first = '507f1f77bcf86cd799439019';
    const second = '507f1f77bcf86cd799439020';
    for (final (id, note, body) in [
      (first, original, 'Original history'),
      (second, other, 'Other history'),
    ]) {
      repo.conversations[id] = {
        'id': id,
        'noteId': note.noteId,
        'title': note.title,
        'snapshot': {
          'noteTitle': note.title,
          'messages': [
            {'role': 'user', 'text': body},
          ],
        },
      };
    }
    repo.conversationCache = jsonEncode({
      'activeSessionId': second,
      'sessions': [],
    });
    final selected = ValueNotifier(original);
    addTearDown(selected.dispose);
    await open(tester, repository: repo, currentNote: selected);
    expect(find.text('Original history'), findsOneWidget);
    expect(find.text('Other history'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());

    selected.value = third;
    await open(tester, repository: repo, currentNote: selected);
    expect(find.text('Unlinked note'), findsOneWidget);
    expect(find.text('Original history'), findsNothing);
    expect(repo.conversations[first]!['noteId'], original.noteId);
    expect(repo.conversations[second]!['noteId'], other.noteId);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('opening without a note restores only unlinked history', (
    tester,
  ) async {
    final repo = AiUiRepository()..replyWithoutTools = true;
    final selected = ValueNotifier<Note?>(null);
    addTearDown(selected.dispose);
    const linked = '507f1f77bcf86cd799439019';
    repo.conversations[linked] = {
      'id': linked,
      'noteId': repo.note.noteId,
      'snapshot': {
        'noteTitle': repo.note.title,
        'messages': [
          {'role': 'user', 'text': 'Linked history'},
        ],
      },
    };
    repo.conversationCache = jsonEncode({
      'activeSessionId': linked,
      'sessions': [],
    });
    await open(tester, repository: repo, currentNote: selected);
    expect(repo.requestedNoteId, 'unlinked');
    expect(find.text('未关联笔记'), findsOneWidget);
    expect(find.text('Linked history'), findsNothing);
    await send(tester, 'General question');
    await tester.pumpAndSettle();
    expect(find.text('Harness completed'), findsOneWidget);
    final general = repo.conversations.values.singleWhere(
      (item) => item['noteId'] == '',
    );
    expect(
      repo.payloads.single['messages'].toString(),
      isNot(contains('Linked history')),
    );
    await tester.pumpWidget(const SizedBox.shrink());

    // Older servers can return a blank-padded CHAR(24) field.
    general['noteId'] = ' ' * 24;
    repo.conversationCache = jsonEncode({
      'activeSessionId': linked,
      'sessions': [],
    });
    await open(tester, repository: repo, currentNote: selected);
    expect(find.text('General question'), findsOneWidget);
    expect(find.text('Linked history'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());

    await open(tester, repository: repo);
    expect(repo.requestedNoteId, repo.note.noteId);
    expect(find.text('Linked history'), findsOneWidget);
    expect(find.text('General question'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('empty conversations stay temporary even after changing models', (
    tester,
  ) async {
    final repo = await open(tester);
    expect(repo.conversationCache, isNull);
    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Fixture · fixture'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Second · other').last);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(repo.conversationCache, isNull);
    expect(repo.conversations, isEmpty);

    repo.replyWithoutTools = true;
    await open(tester, repository: repo);
    await send(tester, 'Keep me');
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.add));
    await tester.pumpAndSettle();
    expect(find.text('Keep me'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(repo.conversations, hasLength(1));
    expect(jsonDecode(repo.conversationCache!)['sessions'], hasLength(1));
    await open(tester, repository: repo);
    expect(find.text('Keep me'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('switching notes brings the conversation choice into view', (
    tester,
  ) async {
    final repo = AiUiRepository();
    final original = repo.note;
    final other = original.copyWith(
      noteId: '507f1f77bcf86cd799439012',
      title: 'Other note',
    );
    const id = '507f1f77bcf86cd799439019';
    repo.conversations[id] = {
      'id': id,
      'noteId': original.noteId,
      'title': 'Original conversation',
      'snapshot': {
        'noteTitle': original.title,
        'messages': List.generate(
          60,
          (index) => {'role': 'user', 'text': 'Prior message $index'},
        ),
      },
    };
    final selected = ValueNotifier(original);
    addTearDown(selected.dispose);
    await open(tester, repository: repo, currentNote: selected);
    final scroll = tester.widget<ListView>(find.byType(ListView)).controller!;
    expect(scroll.position.maxScrollExtent, greaterThan(0));
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.text('Prior message 0').hitTestable(), findsOneWidget);

    selected.value = other;
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(0));
    expect(find.byType(MaterialBanner).hitTestable(), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(MaterialBanner),
        matching: find.text('新建会话'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Other note'), findsOneWidget);
    expect(find.byType(MaterialBanner), findsNothing);
    expect(repo.conversations[id]!['noteId'], original.noteId);
    expect(repo.conversations.keys, [id]);
    expect(jsonDecode(repo.conversationCache!)['sessions'], hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'newer local conversation survives server restore and can be deleted with confirmation',
    (tester) async {
      final repo = AiUiRepository();
      const id = '507f1f77bcf86cd799439099';
      final snapshot = {
        'id': id,
        'noteId': AiUiRepository.id,
        'noteTitle': 'Original',
        'title': 'Saved chat',
        'updatedAt': 2000,
        'profile': '507f1f77bcf86cd799439014',
        'messages': [
          {'role': 'user', 'text': 'Latest local message'},
        ],
        'state': {'conversationId': id, 'messages': []},
      };
      repo.conversationCache = jsonEncode({
        'activeSessionId': id,
        'sessions': [snapshot],
      });
      repo.conversations[id] = {
        'id': id,
        'noteId': AiUiRepository.id,
        'snapshot': {
          ...snapshot,
          'updatedAt': 1000,
          'messages': [
            {'role': 'user', 'text': 'Old remote message'},
          ],
        },
      };
      await open(tester, repository: repo);
      expect(find.text('Latest local message'), findsOneWidget);
      expect(find.text('Old remote message'), findsNothing);
      await tester.tap(find.byIcon(Icons.forum_outlined));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.close).last);
      await tester.pumpAndSettle();
      expect(find.text('删除此会话及其记录？'), findsOneWidget);
      await tester.tap(find.text('确定'));
      await tester.pumpAndSettle();
      expect(repo.conversations.containsKey(id), false);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'new layout has models and authorization below input, no legacy controls',
    (tester) async {
      final repo = await open(tester);
      expect(find.byIcon(Icons.send), findsNothing);
      expect(find.text('包含当前笔记正文'), findsNothing);
      expect(find.text('选择正文片段'), findsNothing);
      expect(find.text('其他笔记本授权范围'), findsNothing);
      expect(find.byType(DropdownButton<AiAuthorization>), findsOneWidget);
      expect(
        tester.getTopLeft(find.byType(DropdownButton<AiAuthorization>)).dy,
        greaterThan(tester.getTopLeft(find.byType(TextField)).dy),
      );
      expect(repo.payloads, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets('Android keyboard send action starts the client harness', (
    tester,
  ) async {
    final repo = await open(tester);
    await tester.enterText(find.byType(TextField).last, 'Improve');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await pumpUntil(tester, () => find.text('核对修改差异').evaluate().isNotEmpty);
    expect(repo.payloads, isNotEmpty);
    expect(repo.saves, 0);
    await tester.tap(find.text('拒绝'));
    await pumpUntil(
      tester,
      () => find.text('Harness completed').evaluate().isNotEmpty,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('switching models keeps and resumes the current conversation', (
    tester,
  ) async {
    final repo = await open(tester);
    await send(tester, 'First prompt');
    await pumpUntil(tester, () => find.text('核对修改差异').evaluate().isNotEmpty);
    await tester.tap(find.text('拒绝'));
    await tester.pumpAndSettle();
    expect(find.text('Harness completed'), findsOneWidget);
    final sessionId = repo.conversations.keys.single;
    final conversationId = repo.payloads.first['conversationId'];

    await tester.tap(find.text('Fixture · fixture'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Second · other').last);
    await tester.pumpAndSettle();
    expect(find.text('First prompt'), findsOneWidget);
    expect(repo.conversations.keys.single, sessionId);
    expect(
      AiChannel.object(repo.conversations[sessionId]!['snapshot'])['profile'],
      '507f1f77bcf86cd799439015',
    );

    repo.replyWithoutTools = true;
    await send(tester, 'Second prompt');
    await pumpUntil(
      tester,
      () => find.text('Harness completed').evaluate().length == 2,
    );
    expect(repo.conversations.keys.single, sessionId);
    expect(repo.payloads.last['conversationId'], conversationId);
    expect(repo.payloads.last['profileId'], '507f1f77bcf86cd799439015');
    expect(repo.payloads.last['profileVersion'], 2);
    expect(
      (repo.payloads.last['messages'] as List).cast<Map>().any(
        (message) => message['role'] == 'tool',
      ),
      false,
    );
    expect(
      (repo.payloads.last['messages'] as List).cast<Map>().map(
        (message) => message['content'],
      ),
      containsAll(['First prompt', 'Second prompt']),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'Enter runs local tools and saves only after reviewing differences',
    (tester) async {
      final repo = await open(tester);
      await send(tester, 'Improve');
      await pumpUntil(tester, () => find.text('核对修改差异').evaluate().isNotEmpty);
      expect(repo.saves, 0);
      expect(find.textContaining('updated body'), findsOneWidget);
      await tester.tap(find.text('接受并保存'));
      await pumpUntil(
        tester,
        () => find.text('Harness completed').evaluate().isNotEmpty,
      );
      expect(repo.saves, 1);
      expect(repo.note.content, 'updated body');
      expect(repo.note.blockExternalMedia, true);
      expect(
        repo.paths.any((p) => p.contains('/sessions') || p.contains('/runs')),
        false,
      );
      expect(find.byIcon(Icons.replay), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets('Alt Enter inserts a newline without sending to the model', (
    tester,
  ) async {
    final repo = await open(tester);
    await tester.enterText(find.byType(TextField).last, 'First line');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await tester.pump();
    expect(
      tester.widget<TextField>(find.byType(TextField).last).controller!.text,
      'First line\n',
    );
    expect(repo.payloads, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('private reads still ask separately under full authorization', (
    tester,
  ) async {
    final repo = await open(tester, private: true);
    await tester.tap(find.byType(DropdownButton<AiAuthorization>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('完全授权').last);
    await tester.pumpAndSettle();
    await send(tester, 'Improve private note');
    for (var i = 0; i < 2; i++) {
      await pumpUntil(
        tester,
        () => find.textContaining('每篇每次读取均需单独授权').evaluate().isNotEmpty,
      );
      expect(repo.saves, 0);
      await tester.tap(find.text('确定'));
      await tester.pump();
    }
    await pumpUntil(
      tester,
      () => find.text('Harness completed').evaluate().isNotEmpty,
    );
    expect(repo.saves, 1);
    expect(find.textContaining('修改前'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('denying private read never sends its body to the proxy', (
    tester,
  ) async {
    final repo = await open(tester, private: true);
    await send(tester, 'Improve');
    await pumpUntil(
      tester,
      () => find.textContaining('每篇每次读取均需单独授权').evaluate().isNotEmpty,
    );
    await tester.tap(find.text('取消'));
    await pumpUntil(
      tester,
      () => find.text('Harness completed').evaluate().isNotEmpty,
    );
    expect(repo.saves, 0);
    expect(jsonEncode(repo.payloads), isNot(contains('original body')));
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'connection failure keeps the sent message for editing and resending',
    (tester) async {
      final repo = await open(tester);
      repo.offline = true;
      await send(tester, 'Keep this prompt');
      await pumpUntil(
        tester,
        () => find.byIcon(Icons.replay).evaluate().isNotEmpty,
      );
      expect(find.text('Keep this prompt'), findsOneWidget);
      expect(repo.saves, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
