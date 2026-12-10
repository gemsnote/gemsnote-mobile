import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gemsnote/domain/models/account.dart';
import 'package:gemsnote/repositories/auth_repository.dart';
import 'package:gemsnote/ui/shared_copy_confirmation.dart';

class CopyRepository implements AuthRepository {
  String? requestedKind;
  @override
  Future<List<Map<String, Object?>>> sharedCopyTargets(
    StoredSession session,
    String ownerId,
    String sourceId,
    String kind,
  ) async {
    expect(ownerId, 'owner');
    expect(sourceId, 'source');
    requestedKind = kind;
    return [
      {'id': 'old', 'title': 'Old copy', 'usn': 7},
    ];
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final session = StoredSession(
    account: Account(
      userId: 'user',
      server: Uri.parse('https://example.test/'),
      username: 'User',
      email: '',
      logo: '',
    ),
    token: 'fixture',
  );
  for (final kind in ['note', 'notebook']) {
    for (final action in ['取消', '复制新副本', '更新旧副本']) {
      testWidgets('$kind duplicate confirmation: $action', (tester) async {
        final repo = CopyRepository();
        Map<String, Object?>? result;
        var finished = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () async {
                    result = await confirmSharedCopy(
                      context,
                      repo,
                      session,
                      'owner',
                      'source',
                      kind,
                    );
                    finished = true;
                  },
                  child: const Text('Copy'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Copy'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text('此共享内容已有副本'), findsOneWidget);
        expect(repo.requestedKind, kind);
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
        expect(finished, true);
        expect(
          result,
          action == '取消'
              ? null
              : action == '复制新副本'
              ? {'copyMode': 'new'}
              : {'copyMode': 'update', 'targetId': 'old', 'usn': 7},
        );
        expect(find.byType(AlertDialog), findsNothing);
      });
    }
  }
}
