import 'package:flutter/material.dart';

import '../l10n/app_strings.dart';
import '../repositories/auth_repository.dart';
import '../services/ai_channel.dart';

class AiProfilesPage extends StatefulWidget {
  const AiProfilesPage({
    super.key,
    required this.repository,
    required this.session,
  });
  final AuthRepository repository;
  final StoredSession session;
  @override
  State<AiProfilesPage> createState() => _AiProfilesPageState();
}

class _AiProfilesPageState extends State<AiProfilesPage> {
  static const _providers = {
    'OpenAI': ('openai-chat', 'https://api.openai.com/v1'),
    'Claude': ('anthropic-messages', 'https://api.anthropic.com/v1'),
    'Gemini': (
      'openai-chat',
      'https://generativelanguage.googleapis.com/v1beta/openai',
    ),
    'DeepSeek': ('openai-chat', 'https://api.deepseek.com'),
    'Qwen': (
      'openai-chat',
      'https://dashscope.aliyuncs.com/compatible-mode/v1',
    ),
    'MiniMax': ('openai-chat', 'https://api.minimax.io/v1'),
    'GLM': ('openai-chat', 'https://open.bigmodel.cn/api/paas/v4'),
    'OpenCode Go': ('openai-chat', 'https://opencode.ai/inference/go/v1'),
    'Cline Pass': ('openai-chat', 'https://api.cline.bot/api/v1'),
  };
  AiChannel? _channel;
  List<AiJson> _profiles = [], _protocols = [];
  String _style = '', _reasoning = '';
  AiJson? _editing;
  final _label = TextEditingController(),
      _model = TextEditingController(),
      _base = TextEditingController(),
      _key = TextEditingController(),
      _limit = TextEditingController(text: '32768');
  final _requestLimits = {
    for (final key in [
      'dailyRequests',
      'concurrentRequests',
      'maxRounds',
      'timeoutSeconds',
      'maxOutputTokens',
    ])
      key: TextEditingController(text: '0'),
  };
  bool _busy = true, _default = false;
  bool? _proxyConfigured;
  bool _useProxy = false;
  Object? _error;
  String? _notice;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final channel = await widget.repository.openAI(widget.session);
      if (!mounted) {
        channel.dispose();
        return;
      }
      _channel = channel;
      await _refresh();
    } on Object catch (e) {
      _error = e;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refresh() async {
    final capabilities = await _channel!.request('/api2/ai/capabilities');
    final ai = AiChannel.object(capabilities['AI']);
    _proxyConfigured = ai['ProxyConfigured'] as bool?;
    _protocols = (ai['Protocols'] as List).map(AiChannel.object).toList();
    if (_style.isEmpty && _protocols.isNotEmpty) {
      _style = '${_protocols.first['id']}';
      _base.text = '${_protocols.first['defaultBaseUrl']}';
      _reasoning = _levels.firstOrNull ?? '';
    }
    final result = await _channel!.request('/api2/ai/profiles');
    _profiles = (result['Profiles'] as List).map(AiChannel.object).toList();
  }

  void _reset() {
    _editing = null;
    _label.clear();
    _model.clear();
    _style = _protocols.firstOrNull?['id']?.toString() ?? '';
    _reasoning = _levels.firstOrNull ?? '';
    _base.text = _protocols.firstOrNull?['defaultBaseUrl']?.toString() ?? '';
    _key.clear();
    _limit.text = '32768';
    for (final value in _requestLimits.values) {
      value.text = '0';
    }
    _default = false;
    _useProxy = false;
  }

  Future<void> _perform(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    try {
      await action();
    } on Object catch (e) {
      _error = e;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(String key) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(tr(context, 'aiTitle')),
          content: Text(tr(context, key)),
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
      ) ==
      true;
  Future<void> _save() => _perform(() async {
    final id = _editing?['id'];
    await _channel!.request(
      id == null ? '/api2/ai/profiles' : '/api2/ai/profiles/$id',
      method: id == null ? 'POST' : 'PATCH',
      body: {
        'label': _label.text.trim(),
        'model': _model.text.trim(),
        'baseUrl': _base.text.trim(),
        if (_proxyConfigured != null ||
            _editing?.containsKey('useProxy') == true)
          'useProxy': _useProxy,
        'apiStyle': _style,
        'reasoning': _reasoning,
        'contextLimit': int.tryParse(_limit.text) ?? 0,
        'limits': {
          for (final entry in _requestLimits.entries)
            entry.key: int.tryParse(entry.value.text) ?? -1,
        },
        'default': _default,
        if (id != null) 'version': _editing!['version'],
        if (_key.text.isNotEmpty) 'apiKey': _key.text,
      },
    );
    _key.clear();
    await _refresh();
    _reset();
    _notice = 'aiConfigurationSaved';
  });
  AiJson? get _protocol =>
      _protocols.where((p) => p['id'] == _style).firstOrNull;
  List<AiJson> get _models => (_protocol?['models'] as List? ?? const [])
      .map(AiChannel.object)
      .toList();
  List<String> get _levels {
    final model = _model.text.trim();
    final exact = _models.where((entry) => entry['id'] == model).firstOrNull;
    if (exact != null) {
      return (exact['reasoningLevels'] as List? ?? const []).cast<String>();
    }
    final familyId = model
        .toLowerCase()
        .split('/')
        .last
        .replaceFirst(RegExp(r'-[0-9]{4}-[0-9]{2}-[0-9]{2}$'), '');
    final host = Uri.tryParse(_base.text.trim())?.host.toLowerCase() ?? '';
    final rules = (_protocol?['reasoningRules'] as List? ?? const []).map(
      AiChannel.object,
    );
    for (final rule in rules) {
      final hosts = rule['hosts'] as List? ?? const [];
      if (hosts.isNotEmpty && !hosts.contains(host)) continue;
      final pattern = rule['pattern'];
      if (pattern is String && RegExp(pattern).hasMatch(familyId)) {
        return (rule['reasoningLevels'] as List? ?? const []).cast<String>();
      }
    }
    return (_protocol?['reasoningLevels'] as List? ?? const []).cast<String>();
  }

  void _modelChanged(String value) => setState(() {
    if (!_levels.contains(_reasoning)) _reasoning = _levels.firstOrNull ?? '';
  });
  String _reasoningLabel(String level) {
    final key = switch (level) {
      'default' => 'aiReasoningDefault',
      'off' || 'none' => 'aiReasoningOff',
      'on' => 'aiReasoningOn',
      'minimal' => 'aiReasoningMinimal',
      'low' => 'aiReasoningLow',
      'medium' => 'aiReasoningMedium',
      'high' => 'aiReasoningHigh',
      'xhigh' => 'aiReasoningExtraHigh',
      'max' => 'aiReasoningMaximum',
      _ => null,
    };
    return key == null ? level : tr(context, key);
  }

  @override
  void dispose() {
    _channel?.dispose();
    for (final c in [
      _label,
      _model,
      _base,
      _key,
      _limit,
      ..._requestLimits.values,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr(context, 'aiModels'))),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(tr(context, 'aiKeyPrivacy')),
        for (final profile in _profiles)
          Card(
            child: ListTile(
              title: Text(
                '${profile['label']}${profile['default'] == true ? ' ★' : ''}',
              ),
              subtitle: Text('${profile['model']}'),
              trailing: PopupMenuButton<String>(
                enabled: !_busy,
                onSelected: (action) async {
                  if (action == 'edit') {
                    setState(() {
                      _editing = profile;
                      _style = '${profile['apiStyle']}';
                      _reasoning = '${profile['reasoning'] ?? 'off'}';
                      _label.text = '${profile['label']}';
                      _model.text = '${profile['model']}';
                      _base.text = '${profile['baseUrl']}';
                      _limit.text = '${profile['contextLimit']}';
                      final limits = profile['limits'] as Map? ?? const {};
                      for (final entry in _requestLimits.entries) {
                        entry.value.text = '${limits[entry.key] ?? 0}';
                      }
                      _default = profile['default'] == true;
                      _useProxy = profile['useProxy'] == true;
                      _key.clear();
                    });
                  }
                  if (action == 'test' && await _confirm('aiTestCost')) {
                    await _perform(() async {
                      await _channel!.request(
                        '/api2/ai/profiles/${profile['id']}/test',
                        method: 'POST',
                        body: {'version': profile['version']},
                      );
                      _notice = 'aiTestSuccess';
                    });
                  }
                  if (action == 'delete' && await _confirm('aiDeleteProfile')) {
                    await _perform(() async {
                      await _channel!.request(
                        '/api2/ai/profiles/${profile['id']}',
                        method: 'DELETE',
                        body: {'version': profile['version']},
                      );
                      await _refresh();
                      if (_editing?['id'] == profile['id']) _reset();
                    });
                  }
                },
                itemBuilder: (context) => [
                  PopupMenuItem(
                    value: 'edit',
                    child: Text(tr(context, 'aiEdit')),
                  ),
                  PopupMenuItem(
                    value: 'test',
                    child: Text(tr(context, 'aiTest')),
                  ),
                  PopupMenuItem(
                    value: 'delete',
                    child: Text(tr(context, 'aiDelete')),
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 16),
        Text(
          tr(context, _editing == null ? 'aiAddModel' : 'aiEditModel'),
          style: Theme.of(context).textTheme.titleMedium,
        ),
        TextField(
          controller: _label,
          enabled: !_busy,
          decoration: InputDecoration(labelText: tr(context, 'aiLabel')),
        ),
        DropdownButtonFormField<String>(
          initialValue: null,
          decoration: InputDecoration(
            labelText: Localizations.localeOf(context).languageCode == 'zh'
                ? '供应商'
                : 'Provider',
          ),
          items: [
            for (final name in _providers.keys)
              DropdownMenuItem(value: name, child: Text(name)),
          ],
          onChanged: _busy
              ? null
              : (name) {
                  if (name == null) return;
                  final p = _providers[name]!;
                  setState(() {
                    _style = p.$1;
                    _base.text = p.$2;
                    _model.clear();
                    _reasoning = _levels.firstOrNull ?? '';
                  });
                },
        ),
        InputDecorator(
          decoration: InputDecoration(labelText: tr(context, 'aiProtocol')),
          child: DropdownButton<String>(
            isExpanded: true,
            value: _protocols.any((p) => p['id'] == _style) ? _style : null,
            items: [
              for (final p in _protocols)
                DropdownMenuItem(
                  value: '${p['id']}',
                  child: Text('${p['label']}'),
                ),
            ],
            onChanged: _busy
                ? null
                : (value) => setState(() {
                    final selected = _protocols.firstWhere(
                      (p) => p['id'] == value,
                    );
                    if (_base.text.isEmpty ||
                        _protocols.any(
                          (p) => p['defaultBaseUrl'] == _base.text,
                        )) {
                      _base.text = '${selected['defaultBaseUrl']}';
                    }
                    _style = value!;
                    _reasoning = _levels.firstOrNull ?? '';
                  }),
          ),
        ),
        InputDecorator(
          decoration: InputDecoration(labelText: tr(context, 'aiReasoning')),
          child: DropdownButton<String>(
            isExpanded: true,
            value: _levels.contains(_reasoning) ? _reasoning : null,
            items: [
              for (final level in _levels)
                DropdownMenuItem(
                  value: level,
                  child: Text(_reasoningLabel(level)),
                ),
            ],
            onChanged: _busy
                ? null
                : (value) => setState(() => _reasoning = value!),
          ),
        ),
        TextField(
          controller: _model,
          enabled: !_busy,
          onChanged: _modelChanged,
          decoration: InputDecoration(labelText: tr(context, 'aiModelId')),
        ),
        if (_models.isNotEmpty)
          PopupMenuButton<String>(
            enabled: !_busy,
            tooltip: tr(context, 'aiModelCandidates'),
            onSelected: (value) {
              _model.text = value;
              _modelChanged(value);
            },
            itemBuilder: (_) => [
              for (final model in _models)
                PopupMenuItem(
                  value: '${model['id']}',
                  child: Text('${model['id']}'),
                ),
            ],
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Text(tr(context, 'aiModelCandidates')),
            ),
          ),
        TextField(
          controller: _base,
          onChanged: _modelChanged,
          enabled: !_busy,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(labelText: tr(context, 'aiBaseUrl')),
        ),
        if (_proxyConfigured != null || _useProxy)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(tr(context, 'aiUseServerProxy')),
            subtitle: _proxyConfigured == true
                ? null
                : Text(tr(context, 'aiProxyNotConfigured')),
            value: _useProxy,
            onChanged: !_busy && (_proxyConfigured == true || _useProxy)
                ? (value) => setState(() => _useProxy = value)
                : null,
          ),
        TextField(
          controller: _key,
          enabled: !_busy,
          obscureText: true,
          enableSuggestions: false,
          autocorrect: false,
          decoration: InputDecoration(
            labelText: tr(context, _editing == null ? 'aiKey' : 'aiReplaceKey'),
          ),
        ),
        TextField(
          controller: _limit,
          enabled: !_busy,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(labelText: tr(context, 'aiContextLimit')),
        ),
        Text(tr(context, 'aiAutoCompaction')),
        ExpansionTile(
          title: Text(tr(context, 'aiRuntimeLimits')),
          children: [
            for (final entry in _requestLimits.entries)
              TextField(
                controller: entry.value,
                enabled: !_busy,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: tr(context, 'aiLimit_${entry.key}'),
                ),
              ),
            Text(tr(context, 'aiLimitsZero')),
          ],
        ),
        SwitchListTile(
          title: Text(tr(context, 'aiDefault')),
          value: _default,
          onChanged: _busy ? null : (value) => setState(() => _default = value),
        ),
        Wrap(
          spacing: 8,
          children: [
            FilledButton(
              onPressed:
                  _busy || _channel == null || !_levels.contains(_reasoning)
                  ? null
                  : _save,
              child: Text(tr(context, 'aiSave')),
            ),
            TextButton(
              onPressed: _busy ? null : () => setState(_reset),
              child: Text(tr(context, 'm0026')),
            ),
          ],
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_error != null)
          Text(
            AppStrings.of(context).errorMessage(_error!),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (_notice != null) Text(tr(context, _notice!)),
      ],
    ),
  );
}
