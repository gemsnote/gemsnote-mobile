import 'dart:convert';

import 'package:flutter/material.dart';

/// Shares the Web slate-blue palette; appearance is a device preference.
abstract final class AppTheme {
  static const chrome = Color(0xff22303d);
  static const darkChrome = Color(0xff0d1216);
  static const accent = Color(0xff3b6382);
  static ThemeData data(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final scheme =
        ColorScheme.fromSeed(
          seedColor: accent,
          brightness: brightness,
        ).copyWith(
          primary: dark ? const Color(0xff7cb0d8) : accent,
          onPrimary: dark ? const Color(0xff11161b) : Colors.white,
          surface: dark ? const Color(0xff191f25) : Colors.white,
          onSurface: dark ? const Color(0xffe4eaf0) : const Color(0xff1e2933),
          onSurfaceVariant: dark
              ? const Color(0xffb2c0cc)
              : const Color(0xff4b5b6b),
          surfaceContainerHighest: dark
              ? const Color(0xff1f272f)
              : const Color(0xffedf1f5),
          outline: dark ? const Color(0xff37424d) : const Color(0xffd2dae2),
        );
    return ThemeData(
      colorScheme: scheme,
      useMaterial3: true,
      scaffoldBackgroundColor: dark
          ? const Color(0xff11161b)
          : const Color(0xfff3f5f8),
      appBarTheme: AppBarTheme(
        backgroundColor: dark ? darkChrome : chrome,
        foregroundColor: Colors.white,
      ),
    );
  }

  // Presentation only: never mutate note HTML or editor snapshots on theme changes.
  static String webStyle(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    return 'html{color-scheme: ${dark ? 'dark' : 'light'}}'
        'body{color:${dark ? '#e4eaf0' : '#1e2933'};background:${dark ? '#191f25' : '#ffffff'}}'
        'a{color:${dark ? '#7cb0d8' : '#2f628c'}}'
        'pre,th{background:${dark ? '#1f272f' : '#edf1f5'}}'
        'td,th,blockquote{border-color:${dark ? '#37424d' : '#d2dae2'}}';
  }

  static String webScript(Brightness brightness) =>
      "(()=>{let s=document.getElementById('gemsnote-theme');if(!s){s=document.createElement('style');s.id='gemsnote-theme';document.head.appendChild(s)}s.textContent=${jsonEncode(webStyle(brightness))}})()";
}

class AppearanceController extends ChangeNotifier {
  AppearanceController({required this.load, required this.save});
  final Future<String> Function() load;
  final Future<void> Function(String) save;
  ThemeMode mode = ThemeMode.system;
  bool _disposed = false;
  int _generation = 0;
  Object? error;
  Future<void> restore() async {
    final generation = ++_generation;
    try {
      final value = await load();
      if (_disposed || generation != _generation) return;
      mode = ThemeMode.values.firstWhere(
        (m) => m.name == value,
        orElse: () => ThemeMode.system,
      );
      error = null;
    } on Object catch (e) {
      if (_disposed || generation != _generation) return;
      error = e;
    }
    if (!_disposed) notifyListeners();
  }

  Future<void> choose(ThemeMode value) async {
    final generation = ++_generation;
    await save(value.name);
    if (_disposed || generation != _generation) return;
    mode = value;
    error = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

class AppearanceScope extends InheritedNotifier<AppearanceController> {
  const AppearanceScope({
    super.key,
    required AppearanceController controller,
    required super.child,
  }) : super(notifier: controller);
  static AppearanceController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AppearanceScope>()?.notifier;
}
