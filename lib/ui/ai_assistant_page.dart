import 'dart:convert';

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
    required this.note,
  });
  final AuthRepository repository;
  final StoredSession session;
  final Note note;
  @override
  State<AiAssistantPage> createState() => _AiAssistantPageState();
}

class _AiAssistantPageState extends State<AiAssistantPage>
    with WidgetsBindingObserver {
  McpClient? _mcp;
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
  Object? _error;
  Cancellation? _run;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _conversationScroll.addListener(_trackScroll);
    _load();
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
      final capabilities = await channel.request('/api2/ai/capabilities');
      if ((capabilities['MCP'] as Map?)?['Configured'] == true) {
        final mcp = McpClient(
          channel: channel,
          persist: (value) => widget.repository.writeMCPPending(
            widget.session,
            widget.note.noteId,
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
            widget.note.noteId,
          ),
        );
        await mcp.load();
        _mcp = mcp;
      }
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
    currentId: widget.note.noteId,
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
      if (_editingRow case final int index) {
        final ordinal = _rows.take(index).where((row) => row.user).length;
        if (!_harness!.rewindToUser(ordinal)) throw StateError('aiInvalidTask');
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
        title: Text(tr(context, 'aiTitle')),
        actions: [
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: tr(context, 'aiModels'),
            onPressed: _busy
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
          if (_loading) const LinearProgressIndicator(),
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
                if (!_followConversation)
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
                    onChanged: _busy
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
                            if (id == _selected) return;
                            if (_rows.isNotEmpty &&
                                !await _confirm(
                                  tr(context, 'aiClientNewConversation'),
                                  const SizedBox.shrink(),
                                )) {
                              return;
                            }
                            if (mounted) {
                              setState(() {
                                _selected = id;
                                _harness = null;
                                _editingRow = null;
                                _rows.clear();
                              });
                            }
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
                  onChanged: _busy
                      ? null
                      : (mode) {
                          if (mode != null) setState(() => _mode = mode);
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
