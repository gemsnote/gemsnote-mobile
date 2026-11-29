import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:gemsnote/core/api/api_exception.dart';
import 'package:gemsnote/l10n/app_strings.dart';
import 'package:gemsnote/services/ai_channel.dart';
import 'package:gemsnote/ui/ai_handoff_dialog.dart';

void main() {
  final draft = <String, Object?>{
    'includeContent': true,
    'previousSummary': '',
    'messages': [
      {'role': 'user', 'content': 'Public user message'},
      {'role': 'assistant', 'content': 'Public answer <img src=x>'},
    ],
  };
  Future<void> open(
    WidgetTester tester,
    Future<AiJson> Function(String, String) confirm,
  ) async {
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
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showDialog<AiJson>(
                context: context,
                barrierDismissible: false,
                builder: (_) => AiHandoffDialog(
                  draft: draft,
                  target: 'New model',
                  confirm: confirm,
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'summary needs explicit user input and cancellation sends nothing',
    (tester) async {
      var calls = 0;
      await open(tester, (text, id) async {
        calls++;
        return {};
      });
      expect(calls, 0);
      expect(
        tester
            .widget<FilledButton>(find.widgetWithText(FilledButton, '确认并创建会话'))
            .onPressed,
        isNull,
      );
      await tester.tap(find.text('参考原会话'));
      await tester.pumpAndSettle();
      expect(find.text('AI 助手: Public answer <img src=x>'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(calls, 0);
      expect(find.text('确认摘要接续'), findsNothing);
    },
  );
  testWidgets(
    'failed confirmation retains text and reuses id until the edit changes',
    (tester) async {
      final attempts = <String>[], texts = <String>[];
      await open(tester, (text, id) async {
        attempts.add(id);
        texts.add(text);
        throw const ApiException('aiContextChanged');
      });
      await tester.enterText(find.byType(TextField), 'Reviewed 😀 summary');
      await tester.pump();
      await tester.ensureVisible(find.text('确认并创建会话'));
      await tester.tap(find.text('确认并创建会话'));
      await tester.pumpAndSettle();
      expect(find.text('Reviewed 😀 summary'), findsOneWidget);
      expect(find.textContaining('参考笔记已变化'), findsOneWidget);
      await tester.tap(find.text('确认并创建会话'));
      await tester.pumpAndSettle();
      expect(attempts[0], matches(RegExp(r'^[a-f0-9]{24}$')));
      expect(attempts[0], attempts[1]);
      await tester.enterText(find.byType(TextField), 'Revised summary');
      await tester.pump();
      await tester.tap(find.text('确认并创建会话'));
      await tester.pumpAndSettle();
      expect(attempts[2], isNot(attempts[1]));
      expect(texts.last, 'Revised summary');
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    },
  );
}
