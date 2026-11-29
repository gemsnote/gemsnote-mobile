import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gemsnote/l10n/app_strings.dart';
import 'package:gemsnote/ui/ai_selection_dialog.dart';

void main() {
  test(
    'selection uses exact source Unicode points and rejects split pairs',
    () {
      expect(aiSelectionRange('私密\r\n😀珠玑\r\n尾', 4, 8), (start: 4, end: 7));
      for (final positions in [(1, 2), (2, 3), (-1, 3), (2, 2), (0, 99)]) {
        expect(
          () => aiSelectionRange('a😀b', positions.$1, positions.$2),
          throwsA(anything),
        );
      }
      expect(() => aiSelectionRange('字' * 8001, 0, 8001), throwsA(anything));
    },
  );

  testWidgets(
    'selection dialog requires explicit reference or Markdown replacement',
    (tester) async {
      Map<String, Object?>? selected;
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: const [AppStrings.delegate],
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  selected = await showDialog<Map<String, Object?>>(
                    context: context,
                    builder: (_) => AiSelectionDialog(
                      source: const {
                        'usn': 7,
                        'content': 'a😀字b',
                        'markdown': true,
                      },
                      digest: 'a' * 64,
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final use = find.widgetWithText(FilledButton, 'Use this passage');
      expect(tester.widget<FilledButton>(use).onPressed, isNull);
      final field = tester.widget<TextField>(find.byType(TextField));
      expect(field.readOnly, isTrue);
      field.controller!.selection = const TextSelection(
        baseOffset: 1,
        extentOffset: 4,
      );
      await tester.pump();
      await tester.tap(find.byType(SwitchListTile));
      await tester.pumpAndSettle();
      await tester.tap(use);
      await tester.pumpAndSettle();
      expect(selected, {
        'usn': 7,
        'contentDigest': 'a' * 64,
        'start': 1,
        'end': 3,
        'mode': 'replace',
      });
      expect(tester.takeException(), isNull);
    },
  );
}
