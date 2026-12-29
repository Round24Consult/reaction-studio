import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app/router.dart';
import 'app/startup.dart';
import 'app/theme.dart';
import 'core/features.dart';
import 'core/providers.dart';
import 'core/social/queue_provider.dart';
import 'core/services/app_paths.dart';
import 'core/services/settings_store.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(AppStartup(initialize: initializeApp));
}

Future<Widget> initializeApp() async {
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  final paths = await AppPaths.load();
  final prefs = await SharedPreferences.getInstance();
  await AppSettings.initializeSecrets(prefs);
  if (Platform.isMacOS && !prefs.containsKey('serverUrl')) {
    await prefs.setString('serverUrl', kDefaultServerUrl);
  }
  final router = buildRouter();
  return ProviderScope(
    overrides: [
      appPathsProvider.overrideWithValue(paths),
      prefsProvider.overrideWithValue(prefs),
    ],
    child: FeatureRefresher(
      child: Consumer(builder: (context, ref, _) {
        if (Platform.isMacOS) ref.read(publishingQueueProvider).start();
        return ReactionStudioApp(router: router);
      }),
    ),
  );
}

class ReactionStudioApp extends StatelessWidget {
  const ReactionStudioApp({super.key, required this.router});

  final GoRouter router;

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      title: 'Reaction Studio',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      routerConfig: router,
    );
  }
}
