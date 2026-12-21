import 'dart:convert';
import 'dart:math';

import '../core/api/api_exception.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/async/cancellation.dart';
import '../domain/models/note.dart';
import '../l10n/app_strings.dart';
import '../repositories/auth_repository.dart';
import '../services/ai_channel.dart';
import '../services/mcp_client.dart';
import '../services/ai_client_harness.dart';
import 'ai_profiles_page.dart';

/// Notes use the client-owned harness so every read can be approved
/// before its text is sent to the model proxy.
class AiAssistantPage extends StatefulWidget {
  const AiAssistantPage({
    super.key,
    required this.repository,
    required this.session,
    this.note,
  });
  final AuthRepository repository;
  final StoredSession session;
  final Note? note;
  @override
  State<AiAssistantPage> createState() => _AiAssistantPageState();
}

class _AiAssistantPageState extends State<AiAssistantPage>
    with WidgetsBindingObserver {
  McpClient? _mcp;
  final _sessions = <AiJson>[];
  String? _activeSession;
  String _noteId = '';
  String _noteTitle = '';
  Note? _noteSwitchTarget;
  bool _sessionsLoaded = false;
  Future<void> _saveQueue = Future.value();
  Future<void> _localSaveQueue = Future.value();
  String _label(String zh, String en) =>
      Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

  // Other clients may have an unresolved operation saved with the dialogue.
  bool _hasConversation(AiJson item) {
    final messages = item['messages'];
    final state = item['state'];
    return messages is List && messages.isNotEmpty ||
        state is Map &&
            (state['pendingWrite'] != null || state['pendingMCP'] != null);
  }

  AiJson _newSession(Note? note) => {
    'id': _conversationId(),
    'noteId': note?.noteId ?? '',
    'noteTitle': note?.title ?? '',
    'title': _label('新会话', 'New conversation'),
    'updatedAt': DateTime.now().millisecondsSinceEpoch,
    'profile': _selected,
    'mode': AiAuthorization.ask.name,
    'messages': <AiJson>[],
    'state': <String, Object?>{},
  };
  String _conversationId() => List.generate(
    12,
    (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  void _restoreConversation(AiJson item) {
    _activeSession = item['id'] as String;
    _noteId = item['noteId'] as String? ?? '';
    _noteTitle = item['noteTitle'] as String? ?? '';
    _rows.clear();
    for (final raw in item['messages'] as List? ?? []) {
      final row = AiChannel.object(raw);
      if (row['role'] != 'user' && row['role'] != 'assistant') continue;
      _rows.add((
        user: row['role'] == 'user',
        text: row['text'] as String? ?? '',
      ));
    }
    final savedProfileId = item['profile'] as String?;
    _selected = savedProfileId ?? _selected;
    if (!_profiles.any((p) => p['id'] == _selected)) {
      _selected = _profiles.firstOrNull?['id'] as String?;
    }
    _harness = _createHarness();
    final state = item['state'];
    if (state is Map && state.isNotEmpty) {
      _harness!.restore(
        AiChannel.object(state),
        savedProfileId: savedProfileId,
      );
    }
    _editingRow = null;
    _activeDiffRow = null;
    _noteSwitchTarget = null;
    _mode =
        AiAuthorization.values
            .where((mode) => mode.name == item['mode'])
            .firstOrNull ??
        AiAuthorization.ask;
    _scrollToLatest();
  }

  Future<void> _persistConversation() {
    if (!_sessionsLoaded || _activeSession == null) return Future.value();
    final item = _sessions.firstWhere((s) => s['id'] == _activeSession);
    item['state'] = _harness?.snapshot() ?? item['state'];
    item['messages'] = _rows
        .map((r) => {'role': r.user ? 'user' : 'assistant', 'text': r.text})
        .toList();
    item['profile'] = _selected;
    item['mode'] = _mode.name;
    if (!_hasConversation(item)) return Future.value();
    item['updatedAt'] = DateTime.now().millisecondsSinceEpoch;
    if (_rows.any((r) => r.user)) {
      item['title'] = String.fromCharCodes(
        _rows.firstWhere((r) => r.user).text.split('\n').first.runes.take(40),
      );
    }
    final encoded = jsonEncode(item);
    final channel = _channel;
    final localSave = _cacheConversations();
    final savedItem = AiChannel.object(jsonDecode(encoded));
    _saveQueue = _saveQueue.catchError((Object _) {}).then((_) async {
      await localSave;
      try {
        await channel?.request(
          '/api2/ai/client-sessions',
          method: 'POST',
          body: {
            'id': savedItem['id'],
            'noteId': savedItem['noteId'],
            'title': savedItem['title'],
            'snapshot': jsonDecode(encoded),
          },
        );
      } on Object catch (e) {
        if (mounted) setState(() => _error = e);
      }
    });
    return _saveQueue;
  }

  Future<void> _cacheConversations() {
    final saved = _sessions.where(_hasConversation).toList();
    final cache = jsonEncode({
      'activeSessionId': saved.any((s) => s['id'] == _activeSession)
          ? _activeSession
          : null,
      'sessions': saved,
    });
    _localSaveQueue = _localSaveQueue
        .then(
          (_) => widget.repository.writeAIConversations(widget.session, cache),
        )
        .catchError((Object e) {
          if (mounted) setState(() => _error = e);
        });
    return _localSaveQueue;
  }

  Future<void> _loadConversations() async {
    if (_sessionsLoaded) return;
    try {
      final raw = await widget.repository.readAIConversations(widget.session);
      if (raw != null) {
        final cache = AiChannel.object(jsonDecode(raw));
        _sessions.addAll(
          (cache['sessions'] as List? ?? [])
              .map(AiChannel.object)
              .where(_hasConversation),
        );
        _activeSession = cache['activeSessionId'] as String?;
      }
    } on Object catch (_) {}
    try {
      final result = await _channel!.request(
        '/api2/ai/client-sessions',
        query: {'noteId': widget.note?.noteId ?? 'unlinked'},
      );
      for (final raw in result['Sessions'] as List? ?? []) {
        final entry = AiChannel.object(raw);
        final snapshot = entry['snapshot'];
        final item = AiChannel.object(
          snapshot is String ? jsonDecode(snapshot) : snapshot,
        );
        if (!_hasConversation(item)) continue;
        item['id'] = entry['id'];
        item['noteId'] = entry['noteId'];
        item['noteTitle'] = entry['noteTitle'] ?? item['noteTitle'];
        item['title'] = entry['title'] ?? item['title'];
        final index = _sessions.indexWhere((s) => s['id'] == item['id']);
        if (index < 0) {
          _sessions.add(item);
        } else if (((item['updatedAt'] as num?) ?? 0) >
            ((_sessions[index]['updatedAt'] as num?) ?? 0)) {
          _sessions[index] = item;
        }
      }
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    }
    if (!mounted) return;
    for (final item in _sessions) {
      item['noteId'] = (item['noteId'] as String? ?? '').trim();
    }
    _sessions.sort(
      (a, b) => ((b['updatedAt'] as num?) ?? 0).compareTo(
        (a['updatedAt'] as num?) ?? 0,
      ),
    );
    _sessionsLoaded = true;
    final previous = _activeSession;
    final item = _conversationForNote(widget.note);
    setState(() => _restoreConversation(item));
    if (previous != item['id'] && _hasConversation(item)) {
      await _cacheConversations();
    }
  }

  AiJson _conversationForNote(Note? note) {
    final matches = _sessions.where((s) => s['noteId'] == (note?.noteId ?? ''));
    final saved =
        matches.where((s) => s['id'] == _activeSession).firstOrNull ??
        matches.firstOrNull;
    if (saved != null) return saved;
    final draft = _newSession(note);
    _sessions.insert(0, draft);
    return draft;
  }

  Future<void> _acceptNoteSwitch({required bool create}) async {
    final note = _noteSwitchTarget;
    if (note == null || _busy || _mcp?.pending != null) return;
    setState(() {
      _noteSwitchTarget = null;
      if (create) {
        final item = _newSession(note);
        _sessions.insert(0, item);
        _restoreConversation(item);
      } else {
        final item = _sessions.firstWhere((s) => s['id'] == _activeSession);
        _noteId = note.noteId;
        _noteTitle = note.title;
        item['noteId'] = _noteId;
        item['noteTitle'] = _noteTitle;
        _harness?.currentId = _noteId;
      }
    });
    await _persistConversation();
  }

  void _newConversation() {
    if (_busy || _mcp?.pending != null) return;
    final item = _newSession(widget.note);
    setState(() {
      _sessions.insert(0, item);
      _restoreConversation(item);
    });
  }

  Future<void> _showConversations() async {
    if (_busy || _mcp?.pending != null) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, refresh) => AlertDialog(
          title: Text(_label('会话列表', 'Conversations')),
          content: SizedBox(
            width: 420,
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final item in _sessions)
                  ListTile(
                    title: Text(item['title'] as String? ?? ''),
                    subtitle: Text(
                      (item['noteId'] as String? ?? '').isEmpty
                          ? _label('未关联笔记', 'No linked note')
                          : item['noteTitle'] as String? ??
                                _label('笔记不可用', 'Note unavailable'),
                    ),
                    onTap: () async {
                      setState(() => _restoreConversation(item));
                      Navigator.pop(dialogContext);
                      await _cacheConversations();
                    },
                    trailing: IconButton(
                      icon: const Icon(Icons.close),
                      onPressed: () async {
                        if (!await _confirm(
                          _label(
                            '删除此会话及其记录？',
                            'Delete this conversation and its history?',
                          ),
                          const SizedBox.shrink(),
                        )) {
                          return;
                        }
                        try {
                          if (_hasConversation(item)) {
                            await _saveQueue;
                            await _channel!.request(
                              '/api2/ai/client-sessions/${item['id']}',
                              method: 'DELETE',
                            );
                          }
                          _sessions.remove(item);
                          if (item['id'] == _activeSession) {
                            setState(
                              () => _restoreConversation(
                                _conversationForNote(widget.note),
                              ),
                            );
                          }
                          await _cacheConversations();
                          if (dialogContext.mounted) refresh(() {});
                        } on Object catch (e) {
                          if (mounted) setState(() => _error = e);
                        }
                      },
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(_label('关闭', 'Close')),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      _stop();
    }
  }

  final _input = TextEditingController();
  final _conversationScroll = ScrollController();
  bool _followConversation = true;
  int? _activeDiffRow;
  void _scrollToLatest() {
    _followConversation = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _conversationScroll.hasClients) {
        _conversationScroll.jumpTo(
          _conversationScroll.position.maxScrollExtent,
        );
      }
    });
  }

  void _trackScroll() {
    if (!_conversationScroll.hasClients) return;
    final atEnd =
        _conversationScroll.position.maxScrollExtent -
            _conversationScroll.offset <=
        48;
    if (atEnd != _followConversation && mounted) {
      setState(() => _followConversation = atEnd);
    }
  }

  final _rows = <({bool user, String text})>[];
  AiChannel? _channel;
  AiClientHarness? _harness;
  List<AiJson> _profiles = [];
  String? _selected;
  int? _editingRow;
  AiAuthorization _mode = AiAuthorization.ask;
  bool _busy = false, _loading = true, _changed = false;
  bool get _loadingConversation => _loading && !_sessionsLoaded;
  Object? _error;
  Cancellation? _run;
  @override
  void initState() {
    super.initState();
    _noteId = widget.note?.noteId ?? '';
    _noteTitle = widget.note?.title ?? '';
    WidgetsBinding.instance.addObserver(this);
    _conversationScroll.addListener(_trackScroll);
    _load();
  }

  @override
  void didUpdateWidget(covariant AiAssistantPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    final note = widget.note;
    if (!_sessionsLoaded || note?.noteId == oldWidget.note?.noteId) return;
    _noteSwitchTarget = note?.noteId == _noteId ? null : note;
    if (_noteSwitchTarget != null) _scrollToLatest();
  }

  Future<void> _load() async {
    try {
      final channel = await widget.repository.openAI(widget.session);
      if (!mounted) {
        channel.dispose();
        return;
      }
      _channel?.dispose();
      _channel = channel;
      final result = await channel.request('/api2/ai/profiles');
      if (!mounted) return;
      setState(() {
        _profiles = (result['Profiles'] as List? ?? [])
            .map(AiChannel.object)
            .toList();
        if (!_profiles.any((p) => p['id'] == _selected)) {
          _selected =
              (_profiles.where((p) => p['default'] == true).firstOrNull ??
                      _profiles.firstOrNull)?['id']
                  as String?;
        }
      });
      await _loadConversations();
      final capabilities = await channel.request('/api2/ai/capabilities');
      if ((capabilities['MCP'] as Map?)?['Configured'] == true) {
        final mcp = McpClient(
          channel: channel,
          persist: (value) => widget.repository.writeMCPPending(
            widget.session,
            'ai-conversations',
            value,
          ),
          confirm: _confirmMCP,
          notify: (text) {
            if (mounted) {
              setState(() => _rows.add((user: false, text: 'MCP · $text')));
            }
          },
        );
        mcp.restore(
          await widget.repository.readMCPPending(
            widget.session,
            'ai-conversations',
          ),
        );
        await mcp.load();
        _mcp = mcp;
      }
      if (!mounted) return;
      if (_harness != null) {
        final state = _harness!.snapshot();
        _harness = _createHarness()..restore(state);
      }
      setState(() {
        _profiles = (result['Profiles'] as List? ?? [])
            .map(AiChannel.object)
            .toList();
        if (!_profiles.any((p) => p['id'] == _selected)) {
          _selected =
              (_profiles.where((p) => p['default'] == true).firstOrNull ??
                      _profiles.firstOrNull)?['id']
                  as String?;
        }
      });
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<bool> _confirm(
    String title,
    Widget content, {
    bool review = false,
    String? acceptLabel,
  }) async {
    if (!mounted || _run?.cancelled == true) return false;
    final result = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: content,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              review ? tr(ctx, 'aiReject') : AppStrings.of(ctx).label('取消'),
            ),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(
              acceptLabel ??
                  (review
                      ? tr(ctx, 'aiAccept')
                      : AppStrings.of(ctx).label('确定')),
            ),
          ),
        ],
      ),
    );
    return result == true && mounted && _run?.cancelled != true;
  }

  Future<bool> _confirmMCP(AiJson details) {
    if (details['operation'] == 'mcp_retry') {
      return _confirm(
        tr(context, 'mcpRetry'),
        SingleChildScrollView(
          child: SelectableText(
            [
              '${details['service']} · ${details['tool']}',
              if (details['code'] is String)
                AppStrings.of(context)
                    .errorMessage(ApiException(details['code'] as String)),
              if (details['detail'] is String) details['detail'] as String,
              if (details['uncertain'] == true && details['risk'] != 'read')
                tr(context, 'mcpRetryUnknown'),
              tr(context, 'mcpRetryHelp'),
              const JsonEncoder.withIndent('  ').convert(details['arguments']),
            ].join('\n'),
            style: const TextStyle(fontSize: 12),
          ),
        ),
        acceptLabel: tr(context, 'mcpRetryButton'),
      );
    }
    return _confirm(
      tr(context, 'mcpConfirm'),
      SingleChildScrollView(
        child: SelectableText(
          '${tr(context, details['identity'] == 'public' ? 'mcpSharedIdentity' : 'mcpPersonalIdentity')}\n'
          '${details['privateNoteId'] != null ? tr(context, 'mcpPrivateOutbound') : ''}\n'
          '${const JsonEncoder.withIndent('  ').convert(details)}',
          style: const TextStyle(fontSize: 12),
        ),
      ),
    );
  }

  Future<void> _recoverMCP({bool acknowledge = false}) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    _run = Cancellation();
    try {
      if (_channel?.closed == true) await _load();
      if (!mounted) return;
      if (acknowledge) {
        if (!await _confirm(
          tr(context, 'mcpChecked'),
          Text(tr(context, 'mcpUnknownHelp')),
        )) {
          return;
        }
        await _mcp!.acknowledge();
      } else {
        final result = await _mcp!.recover();
        if (mounted) {
          setState(
            () =>
                _rows.add((user: false, text: 'MCP · ${result['text'] ?? ''}')),
          );
        }
      }
      _harness = null; // Never replay the interrupted model/tool round.
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _selectMCP() async {
    final mcp = _mcp!;
    var offset = 0, total = 1;
    final directory = <AiJson>[];
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, refresh) => SafeArea(
          child: SizedBox(
            height: MediaQuery.sizeOf(ctx).height * .7,
            child: ListView(
              children: [
                ListTile(
                  title: Text(tr(ctx, 'mcpServices')),
                  trailing: IconButton(
                    onPressed: () => Navigator.pop(ctx),
                    icon: const Icon(Icons.close),
                  ),
                ),
                for (final row in mcp.services.where(
                  (r) => r['enabled'] == true,
                ))
                  CheckboxListTile(
                    title: Text('${AiChannel.object(row['service'])['name']}'),
                    value: !mcp.disabledServices.contains(
                      '${AiChannel.object(row['service'])['id']}',
                    ),
                    onChanged: (value) => refresh(() {
                      final id = '${AiChannel.object(row['service'])['id']}';
                      if (value == true) {
                        mcp.disabledServices.remove(id);
                      } else {
                        mcp.disabledServices.add(id);
                      }
                    }),
                  ),
                for (final tool in directory)
                  CheckboxListTile(
                    title: Text('${tool['serviceName']} · ${tool['name']}'),
                    value: !mcp.disabledTools.contains(
                      '${tool['serviceId']}:${tool['name']}',
                    ),
                    onChanged: (value) => refresh(() {
                      final key = '${tool['serviceId']}:${tool['name']}';
                      if (value == true) {
                        mcp.disabledTools.remove(key);
                      } else {
                        mcp.disabledTools.add(key);
                      }
                    }),
                  ),
                if (offset < total)
                  TextButton(
                    onPressed: () async {
                      try {
                        final result = await mcp.discover(
                          '',
                          offset,
                          forSelection: true,
                        );
                        if (!ctx.mounted) return;
                        refresh(() {
                          directory.addAll(
                            (result['tools'] as List).map(AiChannel.object),
                          );
                          offset = result['nextOffset'] as int;
                          total = result['total'] as int;
                        });
                      } on Object catch (e) {
                        if (mounted) setState(() => _error = e);
                      }
                    },
                    child: Text(tr(ctx, 'mcpMore')),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<bool> _authorize(Note note, bool private) => _confirm(
    tr(context, private ? 'aiPrivateRead' : 'aiReadPermission'),
    Text(note.title),
  );
  Future<bool> _review(Note before, Note after) async {
    if (_mode != AiAuthorization.full) {
      return _confirm(
        tr(context, 'aiClientReview'),
        SizedBox(
          width: 600,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr(context, 'aiBefore'),
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                SelectableText(
                  '${before.title}\n${before.tags.join(', ')}\n${before.content}',
                ),
                const Divider(),
                Text(
                  tr(context, 'aiAfter'),
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                SelectableText(
                  '${after.title}\n${after.tags.join(', ')}\n${after.content}',
                ),
              ],
            ),
          ),
        ),
        review: true,
      );
    }
    setState(() {
      _activeDiffRow = _rows.length;
      _rows.add((
        user: false,
        text:
            '${tr(context, 'aiBefore')}:\n${before.title}\n${before.tags.join(', ')}\n${before.content}\n\n${tr(context, 'aiAfter')}:\n${after.title}\n${after.tags.join(', ')}\n${after.content}',
      ));
    });
    _scrollToLatest();
    await Future<void>.delayed(Duration.zero);
    return true;
  }

  AiClientHarness _createHarness() => AiClientHarness(
    currentId: _noteId,
    mcp: _mcp,
    request: (body) =>
        _channel!.request('/api2/ai/proxy', method: 'POST', body: body),
    loadNote: (id) => widget.repository.clientAINote(widget.session, id),
    loadBooks: () =>
        widget.repository.notebooks(widget.session.account.cacheKey),
    loadNotes: () =>
        widget.repository.noteSummaries(widget.session.account.cacheKey),
    save: (before, after) async {
      final saved = await widget.repository.saveClientAI(
        widget.session,
        before,
        after,
      );
      final index = _activeDiffRow;
      if (mounted && index != null && index < _rows.length) {
        setState(() => _rows.removeAt(index));
      }
      _activeDiffRow = null;
      return saved;
    },
    create: (notebook, title, content, tags) async {
      final note = await widget.repository.createNote(
        widget.session,
        notebookId: notebook,
        isMarkdown: true,
        title: title,
        content: content,
        tags: tags,
      );
      await widget.repository.saveNote(
        widget.session,
        note.copyWith(blockExternalMedia: true),
      );
      return note;
    },
    share: (note, username) =>
        widget.repository.shareNote(widget.session, note, username),
    confirmOperation: (operation, description) => _confirm(
      tr(context, 'aiConfirmOperation'),
      Text('${_operationLabel(operation)}\n$description'),
    ),
    review: _review,
    authorize: _authorize,
    message: (text) {
      if (mounted) {
        setState(() => _rows.add((user: false, text: text)));
        if (_followConversation) _scrollToLatest();
        _persistConversation();
      }
    },
    check: () async {
      _run?.check();
      if (!mounted) throw const SyncCancelled();
      await _channel!.check();
    },
    mode: () => _mode,
  );

  String _operationLabel(String operation) => operation == 'search_notes'
      ? tr(context, 'aiToolSearch')
      : operation == 'list_notebooks'
      ? tr(context, 'aiToolNotebooks')
      : AppStrings.of(context).label(switch (operation) {
          'move_note' => '移动',
          'delete_note' => '删除',
          'share_note' => '共享',
          'create_note' => '新增',
          _ => operation,
        });
  Future<void> _send() async {
    if (_busy || _loading || _input.text.trim().isEmpty || _selected == null) {
      return;
    }
    if (_mcp?.pending != null) {
      setState(() => _error = const ApiException('mcpResultUnknown'));
      return;
    }
    final prompt = _input.text.trim();
    final wasEditing = _editingRow != null;
    setState(() {
      _busy = true;
      _error = null;
    });
    _run = Cancellation();
    if (!wasEditing) {
      setState(() {
        _rows.add((user: true, text: prompt));
        _input.clear();
      });
      _scrollToLatest();
    }
    try {
      if (_channel == null || _channel!.closed) await _load();
      _run!.check();
      final profile = _profiles.firstWhere((p) => p['id'] == _selected);
      _harness ??= _createHarness();
      await _persistConversation();
      if (_editingRow case final int index) {
        _rows.removeRange(index, _rows.length);
        _editingRow = null;
      }
      if (wasEditing) {
        setState(() {
          _rows.add((user: true, text: prompt));
          _input.clear();
        });
        _scrollToLatest();
      }
      _harness!.prepareDialogueHistory(
        _rows
            .take(_rows.length - 1)
            .map(
              (row) => {
                'role': row.user ? 'user' : 'assistant',
                'text': row.text,
              },
            ),
      );
      final repliesBefore = _rows.where((row) => !row.user).length;
      await _harness!.run(prompt, profile);
      if (mounted && _rows.where((row) => !row.user).length == repliesBefore) {
        setState(
          () => _error = const ApiException('aiInvalidProviderResponse'),
        );
      }
      _changed = _changed || _harness!.changed;
    } on SyncCancelled {
      _harness = null;
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      await _persistConversation();
      _run = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  void _stop() {
    _changed = _changed || (_harness?.changed ?? false);
    _run?.cancel();
    _channel?.close();
  }

  @override
  void dispose() {
    _stop();
    WidgetsBinding.instance.removeObserver(this);
    _channel?.dispose();
    _input.dispose();
    _conversationScroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: false,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) {
        _stop();
        Navigator.pop(context, _changed);
      }
    },
    child: Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tr(context, 'aiTitle')),
            Text(
              _noteId.isEmpty ? _label('未关联笔记', 'No linked note') : _noteTitle,
              style: Theme.of(context).textTheme.bodySmall,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.add),
            tooltip: _label('新建会话', 'New conversation'),
            onPressed: _busy || !_sessionsLoaded ? null : _newConversation,
          ),
          IconButton(
            icon: const Icon(Icons.forum_outlined),
            tooltip: _label('会话列表', 'Conversations'),
            onPressed: _busy || !_sessionsLoaded ? null : _showConversations,
          ),
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: tr(context, 'aiModels'),
            onPressed: _busy || _loadingConversation
                ? null
                : () async {
                    await Navigator.push(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => AiProfilesPage(
                          repository: widget.repository,
                          session: widget.session,
                        ),
                      ),
                    );
                    await _load();
                  },
          ),
        ],
      ),
      body: Column(
        children: [
          if (_loading && !_loadingConversation)
            const LinearProgressIndicator(),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(
                AppStrings.of(context).errorMessage(_error!),
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          Expanded(
            child: Stack(
              children: [
                ListView.builder(
                  controller: _conversationScroll,
                  itemCount: _rows.length,
                  itemBuilder: (context, index) {
                    final row = _rows[index];
                    return Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: SelectableText(
                              row.text,
                              style: const TextStyle(
                                fontSize: 13,
                                height: 1.35,
                              ),
                            ),
                          ),
                          if (row.user)
                            IconButton(
                              iconSize: 15,
                              visualDensity: VisualDensity.compact,
                              tooltip: AppStrings.of(context).label('编辑'),
                              onPressed: _busy || _mcp?.pending != null
                                  ? null
                                  : () {
                                      setState(() => _editingRow = index);
                                      _input.text = row.text;
                                    },
                              icon: const Icon(Icons.edit_outlined),
                            ),
                          if (row.user)
                            IconButton(
                              iconSize: 15,
                              visualDensity: VisualDensity.compact,
                              tooltip: AppStrings.of(context).label('重试'),
                              onPressed: _busy
                                  ? null
                                  : () {
                                      _editingRow = index;
                                      _input.text = row.text;
                                      _send();
                                    },
                              icon: const Icon(Icons.replay),
                            ),
                        ],
                      ),
                    );
                  },
                ),
                if (_loadingConversation)
                  Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        const SizedBox(width: 8),
                        Text(_label('正在加载…', 'Loading…')),
                      ],
                    ),
                  ),
                if (!_loadingConversation && !_followConversation)
                  Positioned(
                    right: 12,
                    bottom: 12,
                    child: FloatingActionButton.small(
                      onPressed: _scrollToLatest,
                      tooltip: AppStrings.of(context).label('最新'),
                      child: const Icon(Icons.arrow_downward),
                    ),
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          if (_noteSwitchTarget != null)
            MaterialBanner(
              content: Text(
                _label(
                  '当前笔记已切换，如何处理当前会话？',
                  'The current note changed. What should happen to this conversation?',
                ),
              ),
              actions: [
                TextButton(
                  onPressed: _busy || _mcp?.pending != null
                      ? null
                      : () => _acceptNoteSwitch(create: false),
                  child: Text(
                    _label('切换当前会话', 'Use this note in current conversation'),
                  ),
                ),
                TextButton(
                  onPressed: _busy || _mcp?.pending != null
                      ? null
                      : () => _acceptNoteSwitch(create: true),
                  child: Text(_label('新建会话', 'Start a new conversation')),
                ),
              ],
            ),
          if (_mcp?.pending != null)
            Wrap(
              children: [
                Text(tr(context, 'mcpResultUnknown')),
                TextButton(
                  onPressed: _busy ? null : () => _recoverMCP(),
                  child: Text(tr(context, 'mcpRecover')),
                ),
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => _recoverMCP(acknowledge: true),
                  child: Text(tr(context, 'mcpChecked')),
                ),
              ],
            ),
          if (_busy)
            Row(
              children: [
                const Expanded(child: LinearProgressIndicator()),
                IconButton(
                  onPressed: _stop,
                  tooltip: AppStrings.of(context).label('取消'),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Focus(
              onKeyEvent: (node, event) {
                if (event is KeyDownEvent &&
                    event.logicalKey == LogicalKeyboardKey.enter &&
                    !(_input.value.composing.isValid &&
                        !_input.value.composing.isCollapsed)) {
                  if (HardwareKeyboard.instance.isAltPressed) {
                    final value = _input.value;
                    final start = value.selection.isValid
                        ? value.selection.start
                        : value.text.length;
                    final end = value.selection.isValid
                        ? value.selection.end
                        : value.text.length;
                    _input.value = TextEditingValue(
                      text: value.text.replaceRange(start, end, '\n'),
                      selection: TextSelection.collapsed(offset: start + 1),
                    );
                    return KeyEventResult.handled;
                  }
                  _send();
                  return KeyEventResult.handled;
                }
                return KeyEventResult.ignored;
              },
              child: TextField(
                controller: _input,
                enabled: !_loadingConversation,
                minLines: 1,
                maxLines: 5,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => _send(),
                style: const TextStyle(fontSize: 13),
                decoration: InputDecoration(
                  hintText: tr(context, 'aiClientHint'),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                Expanded(
                  child: DropdownButton<String>(
                    isExpanded: true,
                    value: _selected,
                    style: Theme.of(context).textTheme.bodySmall,
                    items: [
                      for (final profile in _profiles)
                        DropdownMenuItem(
                          value: '${profile['id']}',
                          child: Text(
                            '${profile['label']} · ${profile['model']}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: _busy || _loading
                        ? null
                        : (id) async {
                            if (_mcp?.pending != null) {
                              setState(
                                () => _error = const ApiException(
                                  'mcpResultUnknown',
                                ),
                              );
                              return;
                            }
                            if (id == null || id == _selected) return;
                            setState(() => _selected = id);
                            await _persistConversation();
                          },
                  ),
                ),
                if (_mcp != null)
                  IconButton(
                    tooltip: tr(context, 'mcpServices'),
                    onPressed: _busy ? null : _selectMCP,
                    icon: const Icon(Icons.extension_outlined),
                  ),
                const SizedBox(width: 8),
                DropdownButton<AiAuthorization>(
                  value: _mode,
                  style: Theme.of(context).textTheme.bodySmall,
                  items: [
                    for (final mode in AiAuthorization.values)
                      DropdownMenuItem(
                        value: mode,
                        child: Text(
                          tr(context, switch (mode) {
                            AiAuthorization.ask => 'aiPermissionAsk',
                            AiAuthorization.read => 'aiPermissionRead',
                            AiAuthorization.full => 'aiPermissionFull',
                          }),
                        ),
                      ),
                  ],
                  onChanged: _busy || _loadingConversation
                      ? null
                      : (mode) async {
                          if (mode == null || mode == _mode) return;
                          setState(() => _mode = mode);
                          await _persistConversation();
                        },
                ),
              ],
            ),
          ),
          if (_changed)
            Padding(
              padding: const EdgeInsets.all(6),
              child: Text(
                tr(context, 'aiClientLocal'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
        ],
      ),
    ),
  );
}
