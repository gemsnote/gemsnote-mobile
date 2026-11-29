import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../core/async/cancellation.dart';
import '../core/api/api_exception.dart';
import '../domain/models/note.dart';
import '../l10n/app_strings.dart';
import '../repositories/auth_repository.dart';
import '../services/ai_channel.dart';
import 'ai_profiles_page.dart';
import 'ai_handoff_dialog.dart';
import 'ai_scope_dialog.dart';
import 'ai_selection_dialog.dart';
import 'ai_transfer_card.dart';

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

class _AiAssistantPageState extends State<AiAssistantPage> {
  AiChannel? _channel;
  Cancellation? _subscription;
  final _input = TextEditingController();
  List<AiJson> _profiles = [], _history = [];
  AiJson? _run, _sessionHandoff;
  bool get _switchingModel {
    final profile = _profiles.where((p) => p['id'] == _profile).firstOrNull;
    return _session != null &&
        profile != null &&
        _sessionProfile != '${profile['id']}:${profile['version']}' &&
        _sessionScope == _scopeKey(_scope);
  }

  String? _profile, _session, _sessionProfile;
  String _live = '', _attempt = '', _fingerprint = '';
  String _tool = '';
  String get _toolKey =>
      const {
        'get_current_note': 'aiToolRead',
        'read_note': 'aiToolRead',
        'search_notes': 'aiToolSearch',
        'list_notebooks': 'aiToolNotebooks',
        'propose_note_updates': 'aiToolProposal',
        'propose_note_transfer': 'aiToolProposal',
      }[_tool] ??
      'aiGenerating';
  AiJson _scope = {'notebookIds': <String>[], 'includeContent': false};
  String _sessionScope = '';
  String _scopeKey(Object? value) {
    final map = value is Map ? value : const {};
    final ids =
        (map['notebookIds'] as List? ?? const [])
            .cast<String>()
            .toSet()
            .toList()
          ..sort();
    final shared =
        (map['sharedNoteIds'] as List? ?? const [])
            .cast<String>()
            .toSet()
            .toList()
          ..sort();
    return jsonEncode({
      'notebookIds': ids,
      'sharedNoteIds': shared,
      'includeContent':
          (ids.isNotEmpty || shared.isNotEmpty) &&
          map['includeContent'] == true,
      'allowTransfers': ids.isNotEmpty && map['allowTransfers'] == true,
      if (map['selection'] case final Map selection)
        'selection': {
          for (final key in ['usn', 'contentDigest', 'start', 'end', 'mode'])
            key: selection[key],
        },
    });
  }

  int get _scopeCount =>
      (_scope['notebookIds'] as List).length +
      (_scope['sharedNoteIds'] as List? ?? const []).length;

  Future<void> _selectScope() async {
    if (_busy || _active || _channel == null) return;
    final selected = await showDialog<AiJson>(
      context: context,
      builder: (_) => AiScopeDialog(
        channel: _channel!,
        scope: _scope,
        transfers: _transfers,
      ),
    );
    if (mounted && selected != null) {
      setState(
        () => _scope = {
          ...selected,
          if (_scope['selection'] != null) 'selection': _scope['selection'],
        },
      );
    }
  }

  Future<void> _selectPassage() async {
    if (_busy || _active || _channel == null) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final fresh = await _channel!.prepare(widget.note.noteId);
      if (fresh.title != _source.title ||
          fresh.content != _source.content ||
          !listEquals(fresh.tags, _source.tags)) {
        _source = fresh;
        _changed = true;
        throw const ApiException('aiNoteChanged');
      }
      final response = await _channel!.request(
        '/api2/ai/current-note',
        query: {'noteId': fresh.noteId},
      );
      final source = AiChannel.object(response['Note']);
      if (source['noteId'] != fresh.noteId ||
          source['usn'] != fresh.usn ||
          source['content'] != fresh.content) {
        throw const ApiException('aiNoteChanged');
      }
      if (!mounted) return;
      final selection = await showDialog<AiJson>(
        context: context,
        builder: (_) => AiSelectionDialog(
          source: source,
          digest: '${response['contentDigest']}',
        ),
      );
      if (mounted && selection != null) {
        setState(() {
          _scope = {..._scope, 'selection': selection};
          _include = false;
        });
      }
    } on Object catch (e) {
      if (mounted) _rememberError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  bool _busy = true, _include = true, _available = false;
  bool _loaded = false;
  bool _transfers = false;
  Object? _error;
  late Note _source;
  bool _changed = false;
  bool get _active =>
      ['queued', 'running', 'awaiting_approval'].contains(_run?['status']);

  void _rememberError(Object error) {
    _error = error;
    if (error is ApiException &&
        const {
          'networkUnavailable',
          'requestTimedOut',
          'noteDownloadTimedOut',
          'aiUnavailable',
          'aiEventsUnavailable',
        }.contains(error.code)) {
      _available = false;
    }
  }

  Future<void> _refreshProfiles() async {
    final capability = AiChannel.object(
      (await _channel!.request('/api2/ai/capabilities'))['AI'],
    );
    _available = capability['Available'] == true;
    _transfers = (capability['Tools'] as List? ?? const []).contains(
      'propose_note_transfer',
    );
    _profiles =
        ((await _channel!.request('/api2/ai/profiles'))['Profiles'] as List)
            .map(AiChannel.object)
            .toList();
    if (!_profiles.any((profile) => profile['id'] == _profile)) {
      _profile =
          (_profiles
                      .where((profile) => profile['default'] == true)
                      .firstOrNull ??
                  _profiles.firstOrNull)?['id']
              ?.toString();
    }
  }

  Future<void> _retryConnection() async {
    if (_busy || _channel?.closed == true) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    if (!_loaded) {
      await _load();
      return;
    }
    try {
      // Readiness and masked settings only: never retry a paid run or approval.
      await _refreshProfiles();
    } on Object catch (error) {
      _rememberError(error);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _source = widget.note;
    _load();
  }

  Future<void> _load() async {
    try {
      final channel =
          _channel ?? await widget.repository.openAI(widget.session);
      if (!mounted) {
        channel.dispose();
        return;
      }
      if (_channel == null) {
        _channel = channel;
        channel.addListener(_channelChanged);
      }
      await _refreshProfiles();
      final sessions =
          ((await channel.request(
                    '/api2/ai/sessions',
                    query: {'noteId': widget.note.noteId},
                  ))['Sessions']
                  as List)
              .map(AiChannel.object);
      final previous =
          sessions
              .where(
                (s) =>
                    '${s['activeRunId'] ?? ''}'.isNotEmpty &&
                    _profiles.any((p) => p['id'] == s['profileId']),
              )
              .firstOrNull ??
          sessions
              .where(
                (s) =>
                    s['profileId'] == _profile &&
                    _scopeKey(s['scope']) == _scopeKey(_scope),
              )
              .firstOrNull;
      if (previous != null) {
        _profile = '${previous['profileId']}';
        _scope = previous['scope'] is Map
            ? AiChannel.object(previous['scope'])
            : {'notebookIds': <String>[], 'includeContent': false};
        if (_scope['selection'] != null) _include = false;
        _sessionHandoff = previous['handoff'] is Map
            ? AiChannel.object(previous['handoff'])
            : null;
        if (_sessionHandoff?['includeContent'] == true) _include = true;
        _session = '${previous['id']}';
        _sessionScope = _scopeKey(previous['scope']);
        _sessionProfile =
            '${previous['profileId']}:${previous['profileVersion']}';
        final runs =
            ((await channel.request('/api2/ai/sessions/$_session/runs'))['Runs']
                    as List)
                .map(AiChannel.object)
                .toList();
        if (runs.isNotEmpty) {
          _run = runs.first;
          _live = '${_run!['answer'] ?? ''}';
          _history = runs.skip(1).toList().reversed.toList();
          if (['queued', 'running'].contains(_run!['status'])) {
            unawaited(_follow('${_run!['id']}'));
          }
        }
      }
      _loaded = true;
    } on Object catch (e) {
      _rememberError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _update(AiJson run) {
    if (!mounted) return;
    setState(() {
      _run = run;
      if (!['queued', 'running'].contains(run['status'])) {
        _tool = '';
        _live = '${run['answer'] ?? ''}';
      }
      if (run['status'] == 'failed') _error = ApiException('${run['error']}');
    });
  }

  Future<void> _follow(String id) async {
    _subscription?.cancel();
    final cancel = Cancellation();
    _subscription = cancel;
    var cursor = '0-0';
    var terminal = false;
    while (mounted && !cancel.cancelled && !terminal) {
      try {
        await for (final event in _channel!.events(id, cursor, cancel)) {
          if (!mounted || cancel.cancelled) return;
          if (event.id.isNotEmpty) cursor = event.id;
          if (event.type == 'delta') {
            setState(
              () => _live += '${AiChannel.object(event.data)['text'] ?? ''}',
            );
          }
          if (event.type == 'snapshot') _update(AiChannel.object(event.data));
          if (event.type == 'tool') {
            final data = AiChannel.object(event.data);
            setState(
              () => _tool = data['status'] == 'completed'
                  ? ''
                  : '${data['name'] ?? ''}',
            );
          }
          if (event.type == 'end') terminal = true;
          if (event.type == 'error') {
            throw ApiException('${AiChannel.object(event.data)['code']}');
          }
        }
      } on Object catch (e) {
        if (cancel.cancelled || !mounted) return;
        if (e is ApiException &&
            (e.code == 'NOTLOGIN' ||
                e.code == 'aiTaskNotFound' ||
                e.statusCode == 401)) {
          cancel.cancel();
          setState(() {
            _rememberError(e);
            if (e.code == 'NOTLOGIN' || e.statusCode == 401) {
              _available = false;
            } else {
              _session = null;
              _history = [];
              _run = null;
              _live = '';
            }
          });
          return;
        }
        if (e is ApiException && e.code == 'aiEventsExpired') {
          cursor = '0-0';
          _live = '';
        } else {
          setState(() => _rememberError(e));
        }
      }
      if (terminal || cancel.cancelled || !mounted) return;
      try {
        final run = AiChannel.object(
          (await _channel!.request('/api2/ai/runs/$id'))['Run'],
        );
        _update(run);
        terminal = !['queued', 'running'].contains(run['status']);
      } on Object catch (e) {
        if (mounted) setState(() => _rememberError(e));
        if (e is ApiException &&
            (e.code == 'NOTLOGIN' ||
                e.code == 'aiTaskNotFound' ||
                e.statusCode == 401)) {
          cancel.cancel();
          return;
        }
      }
      if (!terminal) await Future<void>.delayed(const Duration(seconds: 1));
    }
  }

  Future<void> _send() async {
    if (_busy || _active || _input.text.trim().isEmpty || _profile == null) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final fresh = await _channel!.prepare(widget.note.noteId);
      if (!mounted) return;
      if (fresh.title != _source.title ||
          fresh.content != _source.content ||
          !listEquals(fresh.tags, _source.tags)) {
        _source = fresh;
        _changed = true;
        throw const ApiException('aiNoteChanged');
      }
      final profile = _profiles.firstWhere((p) => p['id'] == _profile),
          key =
              '$_profile:${_profiles.firstWhere((p) => p['id'] == _profile)['version']}';
      if (_session == null ||
          _sessionProfile != key ||
          _sessionScope != _scopeKey(_scope)) {
        _session =
            '${AiChannel.object((await _channel!.request('/api2/ai/sessions', method: 'POST', body: {'noteId': fresh.noteId, 'profileId': _profile, 'profileVersion': profile['version'], 'scope': _scope}))['Session'])['id']}';
        _sessionHandoff = null;
        _sessionProfile = key;
        _sessionScope = _scopeKey(_scope);
        _history = [];
        _run = null;
        _live = '';
      }
      final fingerprint = '$_session:${fresh.usn}:$_include:${_input.text}';
      if (fingerprint != _fingerprint) {
        _fingerprint = fingerprint;
        _attempt = 'mobile-${DateTime.now().microsecondsSinceEpoch}';
      }
      final run = AiChannel.object(
        (await _channel!.request(
          '/api2/ai/sessions/$_session/runs',
          method: 'POST',
          body: {
            'requestId': _attempt,
            'message': _input.text,
            'usn': fresh.usn,
            'includeContent': _include,
          },
        ))['Run'],
      );
      if (!mounted) return;
      if (_run != null) _history.add(_run!);
      _input.clear();
      _live = '';
      _fingerprint = '';
      _update(run);
      unawaited(_follow('${run['id']}'));
    } on Object catch (e) {
      _rememberError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _channelChanged() {
    if (mounted && _channel?.closed == true) {
      _subscription?.cancel();
      setState(() {
        _available = false;
        _error = const ApiException('NOTLOGIN');
      });
    }
  }

  Future<void> _manage() async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => AiProfilesPage(
          repository: widget.repository,
          session: widget.session,
        ),
      ),
    );
    if (!mounted || _channel == null || _channel!.closed) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _refreshProfiles();
    } on Object catch (e) {
      _rememberError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _handoff() async {
    if (_busy ||
        _active ||
        !_available ||
        !_switchingModel ||
        _run?['proposalStatus'] == 'pending') {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final channel = _channel!;
      final target = Map<String, dynamic>.from(
        _profiles.firstWhere((p) => p['id'] == _profile),
      );
      final draft = AiChannel.object(
        (await channel.request(
          '/api2/ai/sessions/$_session/handoff',
        ))['Handoff'],
      );
      if (!mounted) return;
      final result = await showDialog<AiJson>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AiHandoffDialog(
          draft: draft,
          target: '${target['label']} · ${target['model']}',
          confirm: (text, requestId) async => AiChannel.object(
            (await channel.request(
              '/api2/ai/sessions',
              method: 'POST',
              body: {
                'noteId': draft['noteId'],
                'profileId': target['id'],
                'profileVersion': target['version'],
                'scope': draft['scope'],
                'handoff': {
                  'sourceSessionId': draft['sourceSessionId'],
                  'digest': draft['digest'],
                  'text': text,
                  'requestId': requestId,
                },
              },
            ))['Session'],
          ),
        ),
      );
      if (result == null || !mounted || channel.closed) return;
      _subscription?.cancel();
      _session = '${result['id']}';
      _sessionProfile = '${target['id']}:${target['version']}';
      _sessionScope = _scopeKey(draft['scope']);
      _sessionHandoff = AiChannel.object(result['handoff']);
      _profile = '${target['id']}';
      if (_sessionHandoff?['includeContent'] == true) _include = true;
      _history = [];
      _run = null;
      _live = '';
    } on Object catch (e) {
      _rememberError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear() async {
    if (_session == null || _busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr(context, 'aiClear')),
        content: Text(tr(context, 'aiClearConfirm')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr(context, 'm0026')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr(context, 'aiConfirm')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await _channel!.request(
        '/api2/ai/sessions/$_session',
        method: 'DELETE',
        body: {},
      );
      _subscription?.cancel();
      _session = null;
      _sessionHandoff = null;
      _run = null;
      _history = [];
      _live = '';
    } on Object catch (e) {
      _rememberError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _action(String action) async {
    if (_busy || _run == null || (action == 'approve' && !_available)) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (action == 'approve') {
        _update(await _channel!.approve(_run!));
        _changed = true;
        if (_run?['localRefreshPending'] != true) {
          final p = AiChannel.object(_run!['proposal']);
          if (p['transfer'] is Map) {
            _source =
                await widget.repository.searchableNote(
                  widget.session.account.cacheKey,
                  _source.noteId,
                ) ??
                _source;
          } else {
            _source = _source.copyWith(
              title: '${p['title']}',
              content: '${p['content']}',
              tags: (p['tags'] as List).cast<String>(),
              usn: (_run!['resultUsn'] as num).toInt(),
            );
          }
        }
      } else {
        _update(
          AiChannel.object(
            (await _channel!.request(
              '/api2/ai/runs/${_run!['id']}/$action',
              method: 'POST',
              body: {},
            ))['Run'],
          ),
        );
        _subscription?.cancel();
      }
    } on Object catch (e) {
      _rememberError(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _channel?.removeListener(_channelChanged);
    _channel?.dispose();
    _input.dispose();
    super.dispose();
  }

  String _richKindLabel(Object? kind) {
    final key = switch (kind) {
      'paragraph' => 'aiRichParagraph',
      'heading' => 'aiRichHeading',
      'quote' => 'aiRichQuote',
      'code' => 'aiRichCode',
      'bulletList' => 'aiRichBulletList',
      'numberedList' => 'aiRichNumberedList',
      _ => null,
    };
    return key == null ? '$kind' : tr(context, key);
  }

  @override
  Widget build(BuildContext context) {
    final proposal = _run?['proposal'] is Map
        ? AiChannel.object(_run!['proposal'])
        : null;
    final transfer = proposal?['transfer'] is Map
        ? AiChannel.object(proposal!['transfer'])
        : null;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (!didPop) Navigator.pop(context, _changed);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(tr(context, 'aiTitle')),
          actions: [
            IconButton(
              onPressed: _busy || _active ? null : _manage,
              tooltip: tr(context, 'aiModels'),
              icon: const Icon(Icons.settings_outlined),
            ),
            IconButton(
              onPressed: _busy ? null : _clear,
              tooltip: tr(context, 'aiClear'),
              icon: const Icon(Icons.delete_sweep_outlined),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              Text(_source.title, maxLines: 1, overflow: TextOverflow.ellipsis),
              Padding(
                padding: const EdgeInsets.all(12),
                child: DropdownButtonFormField<String>(
                  initialValue: _profile,
                  key: ValueKey(_profile),
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: tr(context, 'aiModelId'),
                  ),
                  items: [
                    for (final p in _profiles)
                      DropdownMenuItem(
                        value: '${p['id']}',
                        child: Text(
                          '${p['label']} · ${p['model']}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: _busy || _active
                      ? null
                      : (value) => setState(() => _profile = value),
                ),
              ),
              if (_switchingModel)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Column(
                    children: [
                      Text(tr(context, 'aiHandoffCleanHelp')),
                      TextButton(
                        onPressed:
                            _busy ||
                                _active ||
                                !_available ||
                                _run?['proposalStatus'] == 'pending'
                            ? null
                            : _handoff,
                        child: Text(tr(context, 'aiHandoffContinue')),
                      ),
                    ],
                  ),
                ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    if (_sessionHandoff != null)
                      ExpansionTile(
                        title: Text(tr(context, 'aiHandoffCarried')),
                        children: [
                          SelectableText('${_sessionHandoff!['text']}'),
                        ],
                      ),
                    for (final run in _history) ...[
                      Text(
                        '${run['message'] ?? ''}',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                      SelectableText('${run['answer'] ?? ''}'),
                      const Divider(),
                    ],
                    if (_run != null)
                      Text(
                        '${_run!['message'] ?? ''}',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    SelectableText(_live),
                    if (_tool.isNotEmpty) Text(tr(context, _toolKey)),
                    if (['queued', 'running'].contains(_run?['status'])) ...[
                      const LinearProgressIndicator(),
                      Text(tr(context, 'aiGenerating')),
                    ],
                    if (proposal != null &&
                        _run!['status'] == 'awaiting_approval') ...[
                      if (transfer != null) AiTransferCard(transfer: transfer),
                      if (transfer == null)
                        Text(
                          tr(context, 'aiPending'),
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      for (final field
                          in transfer == null
                              ? ['title', 'content', 'tags']
                              : <String>[])
                        if ('${AiChannel.object(_run!['snapshot'])[field]}' !=
                            '${proposal[field]}') ...[
                          Text(
                            tr(
                              context,
                              field == 'title'
                                  ? 'aiLabel'
                                  : field == 'content'
                                  ? 'aiContent'
                                  : 'aiTags',
                            ),
                          ),
                          if (field == 'content' &&
                              (proposal['richTextChanges'] as List? ?? const [])
                                  .isNotEmpty) ...[
                            for (final raw
                                in proposal['richTextChanges'] as List)
                              Builder(
                                builder: (context) {
                                  final change = AiChannel.object(raw);
                                  return Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: [
                                      Text(
                                        tr(
                                          context,
                                          change['operation'] == 'replaceText'
                                              ? 'aiRichReplaceText'
                                              : 'aiRichAppendBlock',
                                        ),
                                      ),
                                      if (change['kind'] != null)
                                        Text(_richKindLabel(change['kind'])),
                                      Container(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .errorContainer,
                                        padding: const EdgeInsets.all(8),
                                        child: SelectableText(
                                          '${change['before']}',
                                        ),
                                      ),
                                      Container(
                                        color: Theme.of(context)
                                            .colorScheme
                                            .secondaryContainer,
                                        padding: const EdgeInsets.all(8),
                                        child: SelectableText(
                                          '${change['after']}',
                                        ),
                                      ),
                                    ],
                                  );
                                },
                              ),
                            Text(tr(context, 'aiRichStructureHelp')),
                          ] else ...[
                            Container(
                              color: Theme.of(context)
                                  .colorScheme
                                  .errorContainer,
                              padding: const EdgeInsets.all(8),
                              child: SelectableText(
                                '${AiChannel.object(_run!['snapshot'])[field]}',
                              ),
                            ),
                            Container(
                              color: Theme.of(context)
                                  .colorScheme
                                  .secondaryContainer,
                              padding: const EdgeInsets.all(8),
                              child: SelectableText('${proposal[field]}'),
                            ),
                          ],
                        ],
                      Wrap(
                        spacing: 8,
                        children: [
                          FilledButton(
                            onPressed: _busy || !_available
                                ? null
                                : () => _action('approve'),
                            child: Text(
                              tr(
                                context,
                                transfer == null
                                    ? 'aiAccept'
                                    : transfer['operation'] == 'copy'
                                    ? 'aiConfirmCopy'
                                    : 'aiConfirmMove',
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: _busy ? null : () => _action('reject'),
                            child: Text(tr(context, 'aiReject')),
                          ),
                        ],
                      ),
                    ],
                    if (_run?['proposalStatus'] == 'approved')
                      Text(tr(context, 'aiSaved')),
                    if (_run?['localRefreshPending'] == true)
                      Text(tr(context, 'aiLocalRefreshPending')),
                    if (_error != null)
                      Text(
                        AppStrings.of(context).errorMessage(_error!),
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                  ],
                ),
              ),
              if (!_available && !_busy)
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(tr(context, 'aiUnavailable')),
                    if (_channel?.closed != true)
                      TextButton.icon(
                        onPressed: _retryConnection,
                        icon: const Icon(Icons.refresh),
                        label: Text(tr(context, 'aiRetryConnection')),
                      ),
                  ],
                ),
              if (_scopeCount > 0)
                Text(
                  tr(
                    context,
                    _scope['includeContent'] == true
                        ? 'aiScopeContentStatus'
                        : 'aiScopeMetadataStatus',
                    [_scopeCount],
                  ),
                ),
              if ((_scope['sharedNoteIds'] as List? ?? const []).isNotEmpty)
                Text(
                  tr(context, 'aiSharedScopeStatus', [
                    (_scope['sharedNoteIds'] as List).length,
                  ]),
                ),
              if (_profiles.where((p) => p['id'] == _profile).firstOrNull
                  case final p?)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Text('${tr(context, 'aiSendTo')} ${p['baseUrl']}'),
                ),
              Row(
                children: [
                  Expanded(
                    child: CheckboxListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                      value: _include,
                      onChanged:
                          _busy ||
                              _active ||
                              _scope['selection'] != null ||
                              (_sessionHandoff?['includeContent'] == true &&
                                  !_switchingModel &&
                                  _sessionScope == _scopeKey(_scope))
                          ? null
                          : (value) => setState(() => _include = value ?? true),
                      title: Text(tr(context, 'aiIncludeContent')),
                    ),
                  ),
                  IconButton(
                    onPressed: _busy || _active ? null : _selectScope,
                    tooltip: tr(context, 'aiScopeCount', [_scopeCount]),
                    icon: Badge.count(
                      count: _scopeCount,
                      isLabelVisible: _scopeCount > 0,
                      child: const Icon(Icons.folder_shared_outlined),
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  TextButton(
                    onPressed: _busy || _active || !_available
                        ? null
                        : _selectPassage,
                    child: Text(tr(context, 'aiSelectPassage')),
                  ),
                  if (_scope['selection'] case final Map selection) ...[
                    Text(
                      tr(
                        context,
                        selection['mode'] == 'replace'
                            ? 'aiSelectionReplace'
                            : 'aiSelectionReference',
                      ),
                    ),
                    IconButton(
                      onPressed: _busy || _active
                          ? null
                          : () => setState(() => _scope.remove('selection')),
                      tooltip: tr(context, 'aiSelectionRemove'),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ],
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  12,
                  0,
                  12,
                  MediaQuery.viewInsetsOf(context).bottom > 0 ? 4 : 12,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _input,
                        enabled: !_busy && !_active && _available,
                        minLines: 1,
                        maxLines: 4,
                        maxLength: 32000,
                        decoration: InputDecoration(
                          labelText: tr(context, 'aiMessage'),
                        ),
                      ),
                    ),
                    IconButton(
                      onPressed: _busy || _active || !_available ? null : _send,
                      tooltip: tr(context, 'aiSend'),
                      icon: const Icon(Icons.send),
                    ),
                    if (['queued', 'running'].contains(_run?['status']))
                      IconButton(
                        onPressed: _busy ? null : () => _action('cancel'),
                        tooltip: tr(context, 'aiStop'),
                        icon: const Icon(Icons.stop),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
