// The dashboard's switches reaching the app, on a simulator or device, against a real server:
// a switched-off "Download from a link" is hidden at start, and comes back once it is switched
// on in the dashboard and the app returns to the front.
//
//   cd server && RS_ADMIN_PASSWORD=<pw> RS_TOKEN=t RS_PORT=8799 RS_HOST=127.0.0.1 uv run python -m app
//   (switch "Download from a link" off at http://127.0.0.1:8799/admin)
//   flutter test integration_test/features_flow_test.dart -d <simulator-id> \
//     --dart-define=RS_SERVER_URL=http://127.0.0.1:8799 --dart-define=ADMIN_PASSWORD=<pw>
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:reaction_studio/app/router.dart';
import 'package:reaction_studio/core/features.dart';
import 'package:reaction_studio/core/providers.dart';
import 'package:reaction_studio/core/services/app_paths.dart';
import 'package:reaction_studio/main.dart';
import 'package:shared_preferences/shared_preferences.dart';

const adminPassword = String.fromEnvironment('ADMIN_PASSWORD');

Future<void> pause(WidgetTester tester, int ms) async {
  final end = DateTime.now().add(Duration(milliseconds: ms));
  while (DateTime.now().isBefore(end)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> pumpUntil(WidgetTester tester, bool Function() done, {required String reason}) async {
  final end = DateTime.now().add(const Duration(seconds: 30));
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('Timed out: $reason');
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Switches every feature on in the dashboard, as you would by ticking the box.
Future<void> switchEverythingOn() async {
  final dio = Dio(
    BaseOptions(baseUrl: kDefaultServerUrl, followRedirects: false, validateStatus: (s) => s != null && s < 500),
  );
  final login = await dio.post<String>(
    '/admin/login',
    data: 'password=${Uri.encodeQueryComponent(adminPassword)}',
    options: Options(contentType: Headers.formUrlEncodedContentType),
  );
  final cookie = login.headers['set-cookie']!.first.split(';').first;
  final page = await dio.get<String>('/admin', options: Options(headers: {'Cookie': cookie}));
  final csrf = RegExp(r'name="csrf" value="([^"]+)"').firstMatch(page.data!)!.group(1)!;
  final on = AppFeature.values.map((f) => 'on=${Uri.encodeQueryComponent(f.key)}').join('&');
  final saved = await dio.post<String>(
    '/admin/features',
    data: 'csrf=$csrf&$on',
    options: Options(contentType: Headers.formUrlEncodedContentType, headers: {'Cookie': cookie}),
  );
  expect(saved.statusCode, 303);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('switches from the dashboard hide and show features', (tester) async {
    expect(adminPassword, isNotEmpty, reason: 'pass --dart-define=ADMIN_PASSWORD');
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final docs = await Directory.systemTemp.createTemp('features_flow');
    final container = ProviderContainer(
      overrides: [prefsProvider.overrideWithValue(prefs), appPathsProvider.overrideWithValue(AppPaths(docs.path))],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: FeatureRefresher(child: ReactionStudioApp(router: buildRouter())),
      ),
    );

    // A fresh install, no server in Settings: the switches come from the built-in server.
    await pumpUntil(
      tester,
      () => !container.read(featureFlagsProvider).on(AppFeature.sourceDownload),
      reason: 'switch "Download from a link" off in the dashboard first',
    );
    await tester.pumpAndSettle();
    expect(find.text('New reaction'), findsOneWidget);
    expect(find.text('Download video'), findsNothing);
    await tester.tap(find.text('New reaction'));
    await pause(tester, 1500);
    expect(find.text('Write something'), findsOneWidget);
    expect(find.text('Download from a link'), findsNothing);
    await pause(tester, 2500); // for a screenshot
    Navigator.of(tester.element(find.text('Write something'))).pop();
    await tester.pumpAndSettle();

    // Switched back on in the dashboard; the app picks it up when it comes back to the front.
    await switchEverythingOn();
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await pumpUntil(
      tester,
      () => container.read(featureFlagsProvider).on(AppFeature.sourceDownload),
      reason: 'the app should ask again when it comes back',
    );
    await tester.pumpAndSettle();
    expect(find.text('Download video'), findsOneWidget);
    await tester.tap(find.text('New reaction'));
    await pause(tester, 1500);
    expect(find.text('Download from a link'), findsOneWidget);
    await pause(tester, 2500); // for a screenshot
  });
}
