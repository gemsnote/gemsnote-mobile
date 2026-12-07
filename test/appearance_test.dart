import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gemsnote/theme/app_theme.dart';
import 'package:gemsnote/data/database/app_database.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test('device appearance persists, rejects invalid values, and defaults to system', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    final db = await AppDatabase.open(databasePath: inMemoryDatabasePath);
    addTearDown(db.raw.close);
    expect(await db.themePreference(), 'system');
    await db.setThemePreference('dark');
    expect(await db.themePreference(), 'dark');
    await expectLater(db.setThemePreference('invalid'), throwsArgumentError);
    expect(await db.themePreference(), 'dark');
  });

  test('late restore does not overwrite a choice and failed saves keep the prior mode', () async {
    final restore = Completer<String>();
    var fail = false;
    final controller = AppearanceController(
      load: () => restore.future,
      save: (_) async {
        if (fail) throw StateError('disk full');
      },
    );
    addTearDown(controller.dispose);
    final loading = controller.restore();
    await controller.choose(ThemeMode.light);
    restore.complete('dark');
    await loading;
    expect(controller.mode, ThemeMode.light);
    fail = true;
    await expectLater(controller.choose(ThemeMode.dark), throwsStateError);
    expect(controller.mode, ThemeMode.light);
  });

  testWidgets(
    'system appearance follows platform; explicit selection overrides and restores',
    (tester) async {
      final controller = AppearanceController(
        load: () async => 'system',
        save: (_) async {},
      );
      addTearDown(controller.dispose);
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await tester.pumpWidget(
        ListenableBuilder(
          listenable: controller,
          builder: (_, _) => MaterialApp(
            theme: AppTheme.data(Brightness.light),
            darkTheme: AppTheme.data(Brightness.dark),
            themeMode: controller.mode,
            home: Builder(
              builder: (context) => Text(Theme.of(context).brightness.name),
            ),
          ),
        ),
      );
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      expect(find.text('dark'), findsOneWidget);
      await controller.choose(ThemeMode.light);
      await tester.pumpAndSettle();
      expect(find.text('light'), findsOneWidget);
      await controller.choose(ThemeMode.system);
      await tester.pumpAndSettle();
      expect(find.text('dark'), findsOneWidget);
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pumpAndSettle();
      expect(find.text('light'), findsOneWidget);
    },
  );
}
