import 'dart:io';

import 'package:go_router/go_router.dart';

import '../features/publish/destination_publish_sheet.dart';
import '../features/publish/queue_screen.dart';
import '../features/downloader/downloader_screen.dart';
import '../features/editor/editor_screen.dart';
import '../features/export/result_screen.dart';
import '../features/library/library_screen.dart';
import '../features/library/video_workflow.dart';
import '../features/settings/settings_screen.dart';
import '../features/studio/status_composer.dart';
import '../features/studio/studio_screen.dart';

/// Start screen. Defaults to the library; `--dart-define=INITIAL_ROUTE=/export/<id>` opens a
/// screen directly (handy for screenshots and debugging on the simulator).
const _initialRoute = String.fromEnvironment('INITIAL_ROUTE', defaultValue: '/');

GoRouter buildRouter() => GoRouter(
  initialLocation: _initialRoute,
  routes: [
    GoRoute(
      path: '/',
      builder: (context, state) => const LibraryScreen(),
      routes: [
        GoRoute(
          path: 'studio/:sourceId',
          builder: (context, state) => StudioScreen(sourceId: state.pathParameters['sourceId']!),
        ),
        GoRoute(
          path: 'export/:projectId',
          builder: (context, state) => EditorScreen(projectId: state.pathParameters['projectId']!),
        ),
        GoRoute(
          path: 'download',
          builder: (context, state) => DownloaderScreen(initialUrl: state.uri.queryParameters['url']),
        ),
        GoRoute(path: 'edit-video', builder: (_, _) => const VideoWorkflow()),
        GoRoute(path: 'tutorial', builder: (_, _) => const VideoWorkflow(tutorial: true)),
        if (Platform.isMacOS)
          GoRoute(
            path: 'publishing-queue',
            builder: (_, state) => QueueScreen(initialId: state.extra as String?),
          ),
        GoRoute(path: 'publishing-history', builder: (_, _) => const PublicationHistoryScreen()),
        GoRoute(path: 'settings', builder: (context, state) => const SettingsScreen()),
        GoRoute(path: 'status', builder: (context, state) => const StatusComposerScreen()),
        GoRoute(
          path: 'player',
          builder: (context, state) => ResultScreen(args: state.extra! as PlayerArgs),
        ),
      ],
    ),
  ],
);
