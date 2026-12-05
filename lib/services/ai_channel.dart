import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/api/api2_client.dart';
import '../core/api/api_exception.dart';
import '../core/async/cancellation.dart';
import '../domain/models/account.dart';
import '../domain/models/note.dart';

typedef AiJson = Map<String, Object?>;

/// One account-bound, cancellable channel. Keys stay on the server; captured
/// Gemsnote credentials are never retargeted when the active account changes.
class AiChannel extends ChangeNotifier {
  AiChannel({
    required this.api,
    required this.account,
    required this.token,
    required this.validate,
    required this.prepareNote,
    required this.approveRun,
    required this.onClose,
  }) {
    _monitor = Timer.periodic(const Duration(milliseconds: 500), (_) async {
      if (_checking || _closed) return;
      _checking = true;
      try {
        await validate();
      } on Object {
        close();
      } finally {
        _checking = false;
      }
    });
  }
  final Api2Client api;
  final Account account;
  final String token;
  final Future<void> Function() validate;
  final Future<Note> Function(String) prepareNote;
  final Future<AiJson> Function(AiJson) approveRun;
  final VoidCallback onClose;
  final _lifetime = Cancellation();
  final _runs = <String>{};
  final _mcpCalls = <String>{};
  Timer? _monitor;
  bool _closed = false, _checking = false;
  bool get closed => _closed;

  Future<void> check() async {
    _lifetime.check();
    await validate();
    _lifetime.check();
  }

  void _track(Object? value) {
    if (value is! Map) return;
    final id = value['id']?.toString() ?? '';
    if (!RegExp(r'^[a-fA-F0-9]{24}$').hasMatch(id)) return;
    if (['queued', 'running', 'awaiting_approval'].contains(value['status'])) {
      _runs.add(id);
    } else {
      _runs.remove(id);
    }
  }

  Future<AiJson> request(
    String path, {
    String method = 'GET',
    AiJson? body,
    Map<String, String> query = const {},
  }) async {
    await check();
    final mcpId = path == '/api2/mcp/calls' && method == 'POST'
        ? (body?['id'] as String?)
        : null;
    if (mcpId != null && RegExp(r'^[a-fA-F0-9]{24}$').hasMatch(mcpId)) {
      _mcpCalls.add(mcpId);
    }
    final result = await _lifetime.run(
      () => api.aiRequest(
        server: account.server,
        token: token,
        path: path,
        method: method,
        body: body,
        query: query,
      ),
    );
    if (mcpId != null) _mcpCalls.remove(mcpId);
    _track(result['Run']);
    for (final row in (result['Runs'] as List? ?? const [])) {
      _track(row);
    }
    if (_closed) {
      _cancelRemote();
      throw const SyncCancelled();
    }
    await check();
    return result;
  }

  Future<Note> prepare(String noteId) async {
    await check();
    final result = await _lifetime.run(() => prepareNote(noteId));
    await check();
    return result;
  }

  Future<AiJson> approve(AiJson run) async {
    await check();
    final result = await _lifetime.run(() => approveRun(run));
    _track(result);
    await check();
    return result;
  }

  Stream<({String id, String type, Object? data})> events(
    String id,
    String cursor,
    Cancellation subscription,
  ) async* {
    await check();
    // The subscription can end without cancelling this account's other calls.
    unawaited(_lifetime.whenCancelled.then((_) => subscription.cancel()));
    await for (final event in api.aiEvents(
      server: account.server,
      token: token,
      runId: id,
      cursor: cursor,
      cancellation: subscription,
    )) {
      await check();
      if (event.type == 'snapshot') _track(event.data);
      yield event;
    }
  }

  void _cancelRemote() {
    final ids = List<String>.of(_runs);
    _runs.clear();
    final mcpIds = List<String>.of(_mcpCalls);
    _mcpCalls.clear();
    for (final id in mcpIds) {
      unawaited(() async {
        final cleanup = Cancellation();
        try {
          await cleanup
              .run(
                () => api.aiRequest(
                  server: account.server,
                  token: token,
                  path: '/api2/mcp/calls/$id/cancel',
                  method: 'POST',
                  body: const {},
                ),
              )
              .timeout(const Duration(seconds: 3));
        } on Object {
          /* Cancellation never delays local logout. */
        } finally {
          cleanup.cancel();
        }
      }());
    }
    for (final id in ids) {
      unawaited(() async {
        final cancellation = Cancellation();
        try {
          await cancellation
              .run(
                () => api.aiRequest(
                  server: account.server,
                  token: token,
                  path: '/api2/ai/runs/$id/cancel',
                  method: 'POST',
                  body: const {},
                ),
              )
              .timeout(const Duration(seconds: 3));
        } on Object {
          /* Local sign-out must never wait for the provider. */
        } finally {
          cancellation.cancel();
        }
      }());
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _monitor?.cancel();
    _lifetime.cancel();
    _cancelRemote();
    onClose();
    notifyListeners();
  }

  @override
  void dispose() {
    close();
    super.dispose();
  }

  static AiJson object(Object? value) {
    if (value is! Map) throw const ApiException('invalidResponse');
    return Map<String, Object?>.from(value);
  }
}
