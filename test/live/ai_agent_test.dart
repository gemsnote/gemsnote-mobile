import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:gemsnote/core/api/api2_client.dart';
import 'package:gemsnote/core/api/api_exception.dart';
import 'package:gemsnote/core/async/cancellation.dart';
import 'package:gemsnote/data/database/app_database.dart';
import 'package:gemsnote/data/session/session_store.dart';
import 'package:gemsnote/domain/models/note.dart';
import 'package:gemsnote/l10n/app_strings.dart';
import 'package:gemsnote/repositories/auth_repository.dart';
import 'package:gemsnote/services/ai_channel.dart';
import 'package:gemsnote/services/mcp_client.dart';
import 'package:gemsnote/sync/sync_coordinator.dart';
import 'package:gemsnote/ui/ai_assistant_page.dart';

class _RealNetwork extends HttpOverrides {}

/// Platform credential storage is the only repository port replaced here.
/// API2, synchronization, SQLite and the AI UI use their production code.
class _TestSessions implements SessionStore {
  final _values = <String, String>{};
  @override
  Future<void> write(String id, String token) async => _values[id] = token;
  @override
  Future<String?> read(String id) async => _values[id];
  @override
  Future<void> delete(String id) async => _values.remove(id);
}

class _LocalAPI2 extends http.BaseClient {
  _LocalAPI2(this.origin)
    : _inner = IOClient(
        _RealNetwork().createHttpClient(null)..findProxy = (_) => 'DIRECT',
      );
  final String origin;
  final http.Client _inner;
  final paths = <String>[];
  bool offline = false;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    if (offline) throw const SocketException('local fixture disconnected');
    if (request.url.origin != origin ||
        !request.url.path.startsWith('/api2/') ||
        request.url.queryParameters.containsKey('token')) {
      throw StateError('Live Mobile must contact only its local API2 fixture');
    }
    expect(
      request.headers.values.any(
        (value) => value.contains('fixture-model-key'),
      ),
      isFalse,
    );
    paths.add(request.url.path);
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

class _LiveAI {
  _LiveAI(
    this.manifest,
    this.directory,
    this.database,
    this.transport,
    this.api,
    this.sync,
    this.repository,
  );
  final AiJson manifest;
  final Directory directory;
  final AppDatabase database;
  final _LocalAPI2 transport;
  final Api2Client api;
  final SyncCoordinator sync;
  final AuthRepository repository;
  late StoredSession session;
  AiChannel? channel;
  late AiJson profile;
  String get id => manifest['NoteID'] as String;
  String get target => manifest['TargetID'] as String;
  Uri get server => Uri.parse(manifest['Base'] as String);

  static Future<_LiveAI> open() async {
    final path = Platform.environment['GEMSNOTE_AI_LIVE_MANIFEST']!;
    final data = AiChannel.object(jsonDecode(await File(path).readAsString()));
    final base = Uri.parse(data['Base'] as String);
    final model = Uri.parse(data['ModelURL'] as String);
    if (!const [
          'openai-chat',
          'anthropic-messages',
        ].contains(data['APIStyle']) ||
        base.scheme != 'http' ||
        model.scheme != 'http' ||
        base.host != '127.0.0.1' ||
        model.host != '127.0.0.1' ||
        base.userInfo.isNotEmpty ||
        model.userInfo.isNotEmpty ||
        !(data['InitialContent'] as String).startsWith('# MOBILE_AI_LIVE_')) {
      throw StateError('Refusing a non-isolated Mobile AI fixture');
    }
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final directory = await Directory.systemTemp.createTemp(
      'gemsnote-mobile-ai-live-',
    );
    final database = await AppDatabase.open(
      databasePath: '${directory.path}/cache.sqlite',
    );
    final transport = _LocalAPI2(base.origin);
    final version = RegExp(
      r'^version:\s*(\d+\.\d+\.\d+)',
      multiLine: true,
    ).firstMatch(await File('pubspec.yaml').readAsString())!.group(1)!;
    final api = Api2Client(httpClient: transport, clientVersion: version);
    final sync = SyncCoordinator(api, database);
    final repository = AuthRepository(api, database, _TestSessions(), sync);
    final live = _LiveAI(
      data,
      directory,
      database,
      transport,
      api,
      sync,
      repository,
    );
    try {
      final pending = await repository.beginLogin(
        serverAddress: base.toString(),
        identity: 'ai-mobile',
        password: 'fixture-password',
      );
      expect(pending.hasCache, isFalse);
      live.session = await repository.completeLogin(pending, resetCache: false);
      expect(live.session.account.userId, data['UserID']);
      final note = await live.local();
      expect(note.content, data['InitialContent']);
      expect(note.userId, data['UserID']);
      live.channel = await repository.openAI(live.session);
      live.profile = AiChannel.object(
        (await live.channel!.request(
          '/api2/ai/profiles',
          method: 'POST',
          body: {
            'label': 'Mobile live profile',
            'apiStyle': data['APIStyle'],
            'model': data['ModelID'],
            'baseUrl': '${data['ModelURL']}/v1',
            'reasoning': data['Reasoning'],
            'contextLimit': 32768,
            'default': true,
            'apiKey': 'fixture-model-key',
          },
        ))['Profile'],
      );
      expect(live.profile['hasKey'], isTrue);
      expect(jsonEncode(live.profile), isNot(contains('fixture-model-key')));
      final mcpId = data['MCPServiceID'];
      if (mcpId is String && mcpId.isNotEmpty) {
        final services = await live.channel!.request('/api2/mcp/services');
        final row = (services['Services'] as List)
            .map(AiChannel.object)
            .firstWhere(
              (row) => AiChannel.object(row['service'])['id'] == mcpId,
            );
        await live.channel!.request(
          '/api2/mcp/services/$mcpId/connection',
          method: 'PUT',
          body: {
            'enabled': true,
            'version': AiChannel.object(row['service'])['version'],
          },
        );
        var grants = 0;
        final mcp = McpClient(
          channel: live.channel!,
          persist: (v) => repository.writeMCPPending(live.session, live.id, v),
          confirm: (_) async {
            grants++;
            return true;
          },
          notify: (_) {},
        );
        await mcp.load();
        final catalog = await mcp.discover('', 0);
        final tool = AiChannel.object((catalog['tools'] as List).first);
        final result = await mcp.execute(
          'mcp_call_tool',
          {
            'serviceId': mcpId,
            'tool': tool['name'],
            'revision': tool['revision'],
            'arguments': {'text': 'Mobile live MCP'},
          },
          ask: false,
          privateSources: [],
        );
        expect(result['text'], startsWith('synthetic response'));
        expect(grants, 1);
        expect(await repository.readMCPPending(live.session, live.id), null);
      }
      return live;
    } on Object {
      await live.close();
      rethrow;
    }
  }

  Future<Note> local([String? noteId]) async =>
      (await database.cachedNote(session.account.cacheKey, noteId ?? id))!;
  Future<Note> remote([String? noteId]) async => (await api.getConflictSnapshot(
    server: server,
    token: manifest['Token'] as String,
    noteId: noteId ?? id,
  )).note;
  Future<String> newSession({bool copy = false, String? noteId}) async {
    return AiChannel.object(
          (await channel!.request(
            '/api2/ai/sessions',
            method: 'POST',
            body: {
              'noteId': noteId ?? id,
              'profileId': profile['id'],
              'profileVersion': profile['version'],
              'scope': {
                'notebookIds': copy ? [target] : <String>[],
                'includeContent': false,
                'allowTransfers': copy,
              },
            },
          ))['Session'],
        )['id']
        as String;
  }

  Future<AiJson> start(
    String sessionId,
    String message, {
    String state = 'awaiting_approval',
    String? noteId,
  }) async {
    final current = await channel!.prepare(noteId ?? id);
    final created = AiChannel.object(
      (await channel!.request(
        '/api2/ai/sessions/$sessionId/runs',
        method: 'POST',
        body: {
          'requestId': 'live-${DateTime.now().microsecondsSinceEpoch}',
          'message': message,
          'usn': current.usn,
          'includeContent': true,
        },
      ))['Run'],
    );
    return waitRun(created['id'] as String, state);
  }

  Future<AiJson> waitRun(
    String runId,
    String state, {
    bool captured = false,
  }) async {
    final timer = Stopwatch()..start();
    while (timer.elapsed < const Duration(seconds: 25)) {
      final result = captured
          ? await api.aiRequest(
              server: server,
              token: manifest['Token'] as String,
              path: '/api2/ai/runs/$runId',
            )
          : await channel!.request('/api2/ai/runs/$runId');
      final run = AiChannel.object(result['Run']);
      if (run['status'] == state) return run;
      if (run['status'] == 'failed') {
        fail('Live Mobile task failed: ${run['error']}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
    throw StateError('Live Mobile task did not reach $state');
  }

  Future<void> core() async {
    await repository.saveEditedText(
      session,
      id,
      'Mobile local edit',
      '# Dirty Mobile draft 😀',
    );
    expect((await remote()).content, manifest['InitialContent']);
    expect(
      await repository.pendingNoteIds(session.account.cacheKey),
      contains(id),
    );
    final prepared = await channel!.prepare(id);
    expect(prepared.noteId, id);
    expect((await remote()).content, '# Dirty Mobile draft 😀');
    expect(await repository.pendingNoteIds(session.account.cacheKey), isEmpty);
    final editSession = await newSession();
    var run = await start(editSession, 'Review the uploaded Mobile draft');
    await repository.saveEditedText(
      session,
      id,
      'Mobile local edit',
      '# A later local draft',
    );
    await expectLater(
      channel!.approve(run),
      throwsA(
        isA<ApiException>().having(
          (error) => error.code,
          'code',
          'aiNoteChanged',
        ),
      ),
    );
    expect((await remote()).content, '# Dirty Mobile draft 😀');
    expect((await local()).content, '# A later local draft');
    await channel!.request(
      '/api2/ai/runs/${run['id']}/reject',
      method: 'POST',
      body: {},
    );
    run = await start(editSession, 'Review the new uploaded Mobile draft');
    final approved = await channel!.approve(run);
    final replayed = await channel!.approve(run);
    expect(replayed['resultUsn'], approved['resultUsn']);
    expect(approved['localRefreshPending'], isNot(true));
    final edited = await local();
    expect(edited.content, '# AI HTTP body');
    expect(edited.title, 'AI HTTP title');
    expect(edited.usn, approved['resultUsn']);
    expect(edited.blockExternalMedia, isTrue);
    expect(await repository.pendingNoteIds(session.account.cacheKey), isEmpty);
    final copy = await start(await newSession(copy: true), 'COPY_HTTP_FIXTURE');
    final copied = await channel!.approve(copy);
    expect(copied['localRefreshPending'], isNot(true));
    final copyId = copied['resultNoteId'] as String;
    expect(copyId, isNot(id));
    final cachedCopy = await local(copyId);
    expect(cachedCopy.notebookId, target);
    expect(cachedCopy.content, edited.content);
    expect(cachedCopy.usn, copied['resultUsn']);
    expect(cachedCopy.blockExternalMedia, isTrue);
    expect((await remote(copyId)).content, cachedCopy.content);
    expect((await local()).usn, edited.usn);
    final richId = manifest['RichNoteID'] as String;
    final richOriginal = await local(richId);
    expect(richOriginal.isMarkdown, isFalse);
    final richRun = await start(
      await newSession(noteId: richId),
      'RICH_HTTP_FIXTURE',
      noteId: richId,
    );
    expect(
      AiChannel.object(richRun['proposal'])['richTextChanges'],
      hasLength(2),
    );
    expect((await remote(richId)).content, richOriginal.content);
    final richApproved = await channel!.approve(richRun);
    expect(richApproved['localRefreshPending'], isNot(true));
    final richCached = await local(richId);
    expect(richCached.isMarkdown, isFalse);
    expect(richCached.blockExternalMedia, isTrue);
    expect(richCached.usn, richApproved['resultUsn']);
    final replaced = richOriginal.content.replaceFirst(
      'Original rich text',
      'Reviewed &lt;literal&gt; &amp; text',
    );
    expect(richCached.content, '$replaced<p>Appended paragraph</p>');
    expect((await remote(richId)).content, richCached.content);
    final handoffStyle = manifest['APIStyle'] == 'openai-chat'
        ? 'anthropic-messages'
        : 'openai-chat';
    final targetProfile = AiChannel.object(
      (await channel!.request(
        '/api2/ai/profiles',
        method: 'POST',
        body: {
          'label': 'Mobile handoff target',
          'apiStyle': handoffStyle,
          'model': 'handoff-fixture',
          'baseUrl': '${manifest['ModelURL']}/v1',
          'reasoning': handoffStyle == 'openai-chat' ? 'default' : 'off',
          'contextLimit': 32768,
          'apiKey': 'fixture-model-key',
        },
      ))['Profile'],
    );
    final draft = AiChannel.object(
      (await channel!.request(
        '/api2/ai/sessions/$editSession/handoff',
      ))['Handoff'],
    );
    final carried = AiChannel.object(
      (await channel!.request(
        '/api2/ai/sessions',
        method: 'POST',
        body: {
          'noteId': id,
          'profileId': targetProfile['id'],
          'profileVersion': targetProfile['version'],
          'scope': draft['scope'],
          'handoff': {
            'sourceSessionId': editSession,
            'digest': draft['digest'],
            'text': 'USER_CONFIRMED_HANDOFF_HTTP',
            'requestId': '507f1f77bcf86cd799439099',
          },
        },
      ))['Session'],
    );
    expect(AiChannel.object(carried['handoff'])['includeContent'], isTrue);
    final continued = await start(
      '${carried['id']}',
      'Continue the reviewed summary',
      state: 'completed',
    );
    expect(continued['answer'], 'HANDOFF_CONFIRMED');
  }

  Future<void> switchAccount() async {
    final waiting = await start(
      await newSession(),
      'WAIT_FIXTURE',
      state: 'running',
    );
    final subCancel = Cancellation();
    var streamClosed = false;
    final stream = channel!
        .events(waiting['id'] as String, '0-0', subCancel)
        .listen(
          (_) {},
          onError: (Object _) {},
          onDone: () => streamClosed = true,
        );
    try {
      final next = await repository.beginLogin(
        serverAddress: server.toString(),
        identity: 'admin',
        password: 'gemsnote',
      );
      final active = await repository.completeLogin(next, resetCache: false);
      expect(active.account.userId, isNot(session.account.userId));
      expect(channel!.closed, isTrue);
      expect(
        (await repository.restore())!.account.userId,
        active.account.userId,
      );
      await waitRun(waiting['id'] as String, 'cancelled', captured: true);
      final timer = Stopwatch()..start();
      while (!streamClosed && timer.elapsed < const Duration(seconds: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      expect(streamClosed, isTrue);
      expect(await database.cachedNote(active.account.cacheKey, id), isNull);
      expect((await local()).content, '# AI HTTP body');
    } finally {
      subCancel.cancel();
      await stream.cancel();
    }
  }

  Future<void> close() async {
    channel?.dispose();
    await sync.cancel();
    transport.close();
    await database.raw.close();
    await directory.delete(recursive: true);
  }
}

void main() {
  final enabled =
      Platform.environment['GEMSNOTE_AI_E2E'] == '1' &&
      (Platform.environment['GEMSNOTE_AI_LIVE_MANIFEST'] ?? '').isNotEmpty;
  testWidgets(
    'live API2, disk SQLite, dirty protection, AI UI and account isolation',
    (tester) async {
      final live = (await tester.runAsync(_LiveAI.open))!;
      tester.view.physicalSize = const Size(412, 915);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      Future<void> pumpUntil(bool Function() done) async {
        final elapsed = Stopwatch()..start();
        while (!done()) {
          if (elapsed.elapsed > const Duration(seconds: 30)) {
            fail('Live Mobile UI did not reach the expected state');
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump(const Duration(milliseconds: 25));
        }
      }

      try {
        await tester.runAsync(live.core);
        await tester.runAsync(
          () => live.repository.saveEditedText(
            live.session,
            live.id,
            'AI HTTP title',
            '# Mobile UI draft 😀',
          ),
        );
        final edited = (await tester.runAsync(live.local))!;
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
              repository: live.repository,
              session: live.session,
              note: edited,
            ),
          ),
        );
        await pumpUntil(
          () => find
              .byWidgetPredicate(
                (widget) =>
                    widget is DropdownButton<String> && widget.value != null,
              )
              .evaluate()
              .isNotEmpty,
        );
        await tester.enterText(
          find.byType(TextField).last,
          'Review the actual Mobile UI draft',
        );
        live.transport.offline = true;
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        final offlineMessage = const AppStrings(Locale('zh'))
            .errorMessage(const ApiException('networkUnavailable'));
        await pumpUntil(() => find.text(offlineMessage).evaluate().isNotEmpty);
        live.transport.offline = false;
        expect((await tester.runAsync(live.remote))!.content, '# AI HTTP body');
        await tester.tap(find.byIcon(Icons.replay));
        await pumpUntil(() => find.text('核对修改差异').evaluate().isNotEmpty);
        expect((await tester.runAsync(live.remote))!.content, '# AI HTTP body');
        final accept = find.widgetWithText(FilledButton, '接受并保存');
        await tester.ensureVisible(accept);
        await tester.tap(accept);
        await pumpUntil(
          () => find.text('Harness completed').evaluate().isNotEmpty,
        );
        final current = (await tester.runAsync(live.local))!;
        expect(current.content, '# AI HTTP body');
        expect(current.blockExternalMedia, isTrue);
        await tester.runAsync(() => live.repository.synchronize(live.session));
        expect((await tester.runAsync(live.remote))!.content, current.content);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(live.switchAccount);
        expect(live.transport.paths, contains('/api2/ai/profiles'));
        expect(live.transport.paths, contains('/api2/note/getNoteContents'));
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(live.close);
      }
    },
    skip: !enabled,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
