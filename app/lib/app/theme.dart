import 'package:flutter/material.dart';

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFFFF3B30),
    brightness: Brightness.dark,
  ).copyWith(surface: const Color(0xFF0E0E10));
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    scaffoldBackgroundColor: const Color(0xFF0E0E10),
    appBarTheme: const AppBarTheme(backgroundColor: Color(0xFF0E0E10), centerTitle: false),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating),
  );
}
