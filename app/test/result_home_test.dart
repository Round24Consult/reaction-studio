import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:reaction_studio/features/export/result_screen.dart';
// video_player exposes its test hook only through its platform dependency.
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

// Navigation must work even while the preview is loading.
class _LoadingPlayer extends VideoPlayerPlatform {
  @override
  Future<void> init() async {}

  @override
  Future<int> createWithOptions(VideoCreationOptions options) async => 1;

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => const Stream.empty();

  @override
  Future<void> dispose(int playerId) async {}
}

Future<GoRouter> _openResult(WidgetTester tester) async {
  final original = VideoPlayerPlatform.instance;
  VideoPlayerPlatform.instance = _LoadingPlayer();
  addTearDown(() => VideoPlayerPlatform.instance = original);

  final router = GoRouter(
    initialLocation: '/export/42',
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => const Text('Library'),
        routes: [
          GoRoute(
            path: 'export/:projectId',
            builder: (_, _) => const Text('Editor'),
          ),
          GoRoute(
            path: 'player',
            builder: (_, state) =>
                ResultScreen(args: state.extra! as PlayerArgs),
          ),
        ],
      ),
    ],
  );
  addTearDown(router.dispose);
  await tester.pumpWidget(MaterialApp.router(routerConfig: router));
  await tester.pumpAndSettle();
  expect(find.text('Editor'), findsOneWidget);
  router.push(
    '/player',
    extra: const PlayerArgs(path: 'test.mp4', title: 'Test'),
  );
  await tester.pump();
  // The loading indicator keeps animating, so only finish the route transition.
  await tester.pump(const Duration(milliseconds: 500));
  expect(find.byType(ResultScreen), findsOneWidget);
  return router;
}

void main() {
  testWidgets('Home returns directly to the library', (tester) async {
    final router = await _openResult(tester);
    await tester.tap(
      find.descendant(of: find.byType(AppBar), matching: find.text('Home')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Library'), findsOneWidget);
    expect(router.canPop(), isFalse);
  });

  testWidgets('Back still returns to the editor', (tester) async {
    final router = await _openResult(tester);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    expect(find.text('Editor'), findsOneWidget);
    expect(router.canPop(), isTrue);
  });
}
