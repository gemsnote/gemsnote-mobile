import 'package:flutter/material.dart';

import '../core/api/api_exception.dart';
import '../l10n/app_strings.dart';
import '../repositories/auth_repository.dart';
import '../services/ai_channel.dart';

/// User-owned connections only. Administration and public keys stay on Web.
class McpServicesPage extends StatefulWidget {
  const McpServicesPage({
    super.key,
    required this.repository,
    required this.session,
  });
  final AuthRepository repository;
  final StoredSession session;
  @override
  State<McpServicesPage> createState() => _McpServicesPageState();
}

class _McpServicesPageState extends State<McpServicesPage> {
  AiChannel? _channel;
  List<AiJson> _rows = [];
  bool _busy = true;
  Object? _error;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      _channel ??= await widget.repository.openAI(widget.session);
      final caps = await _channel!.request('/api2/ai/capabilities');
      if ((caps['MCP'] as Map?)?['Configured'] != true) {
        throw const ApiException('mcpUnavailable');
      }
      final result = await _channel!.request('/api2/mcp/services');
      if (mounted) {
        setState(
          () => _rows = (result['Services'] as List)
              .map(AiChannel.object)
              .toList(),
        );
      }
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _change(AiJson row, bool enabled, {bool replace = false}) async {
    final service = AiChannel.object(row['service']);
    String? secret;
    if (enabled &&
        service['mode'] == 'personal' &&
        (replace || row['needsCredential'] == true)) {
      var draft = '';
      try {
        secret = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('${service['name']}'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('${service['credentialHelp'] ?? ''}'),
                TextFormField(
                  initialValue: '',
                  onChanged: (value) => draft = value,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  maxLength: 16384,
                  decoration: InputDecoration(
                    labelText:
                        '${service['credentialLabel'] ?? tr(ctx, 'mcpCredential')}',
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: Text(AppStrings.of(ctx).label('取消')),
              ),
              FilledButton(
                onPressed: () =>
                    draft.isEmpty ? null : Navigator.pop(ctx, draft),
                child: Text(tr(ctx, 'mcpVerify')),
              ),
            ],
          ),
        );
      } finally {
        draft = ''; // The form owns its controller until the route unmounts.
      }
      if (secret == null || !mounted) return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _channel!.request(
        '/api2/mcp/services/${service['id']}/connection',
        method: 'PUT',
        body: {
          'version': service['version'],
          'enabled': enabled,
          'credential': ?secret,
        },
      );
      await _load();
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      secret = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear(AiJson row) async {
    final allowed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr(ctx, 'mcpClear')),
        content: Text(tr(ctx, 'mcpClearHelp')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(AppStrings.of(ctx).label('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(AppStrings.of(ctx).label('确定')),
          ),
        ],
      ),
    );
    if (allowed != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await _channel!.request(
        '/api2/mcp/services/${AiChannel.object(row['service'])['id']}/credential',
        method: 'DELETE',
      );
      await _load();
    } on Object catch (e) {
      if (mounted) setState(() => _error = e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _channel?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(tr(context, 'mcpServices'))),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        if (_busy) const LinearProgressIndicator(),
        if (_error != null)
          Text(
            AppStrings.of(context).errorMessage(_error!),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (!_busy && _error == null && _rows.isEmpty)
          Text(tr(context, 'mcpEmpty')),
        for (final row in _rows)
          Builder(
            builder: (context) {
              final s = AiChannel.object(row['service']);
              return Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${s['name']}',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text('${s['description'] ?? ''}'),
                      Text(
                        tr(
                          context,
                          s['mode'] == 'public'
                              ? 'mcpSharedIdentity'
                              : 'mcpPersonalIdentity',
                        ),
                      ),
                      Text(
                        tr(
                          context,
                          row['enabled'] == true
                              ? 'mcpEnabled'
                              : row['selected'] == true
                              ? 'mcpSelected'
                              : 'mcpDisabled',
                        ),
                      ),
                      Wrap(
                        spacing: 8,
                        children: [
                          TextButton(
                            onPressed:
                                _busy ||
                                    s['enabled'] != true &&
                                        row['selected'] != true
                                ? null
                                : () => _change(row, row['selected'] != true),
                            child: Text(
                              tr(
                                context,
                                row['selected'] == true
                                    ? 'mcpDisable'
                                    : 'mcpEnable',
                              ),
                            ),
                          ),
                          if (s['mode'] == 'personal') ...[
                            TextButton(
                              onPressed: _busy || s['enabled'] != true
                                  ? null
                                  : () => _change(row, true, replace: true),
                              child: Text(tr(context, 'mcpCredential')),
                            ),
                            if (row['hasCredential'] == true)
                              TextButton(
                                onPressed: _busy ? null : () => _clear(row),
                                child: Text(tr(context, 'mcpClear')),
                              ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
      ],
    ),
  );
}
