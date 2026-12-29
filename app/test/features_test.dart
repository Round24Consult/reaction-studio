import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/ai/ai_services.dart';
import 'package:reaction_studio/core/features.dart';
import 'package:reaction_studio/core/providers.dart';
import 'package:reaction_studio/core/services/app_paths.dart';
import 'package:reaction_studio/core/services/download_api.dart';
import 'package:reaction_studio/core/social/social_models.dart';
import 'package:reaction_studio/features/common/source_picker_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Answers every request with [reply] and keeps what was asked.
class FakeServer implements HttpClientAdapter {
  FakeServer(this.reply);
  final ResponseBody Function(RequestOptions o) reply;
  final List<RequestOptions> asked = [];
  final List<Object?> bodies = [];

  @override
  Future<ResponseBody> fetch(RequestOptions o, Stream<Uint8List>? body, Future<void>? cancel) async {
    asked.add(o);
    bodies.add(o.data);
    return reply(o);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody json(int status, Object body) =>
    ResponseBody.fromString(jsonEncode(body), status, headers: {Headers.contentTypeHeader: [Headers.jsonContentType]});

Future<ProviderContainer> container({
  Map<String, Object> prefs = const {},
  FeatureFetch? fetch,
  List<Override> extra = const [],
}) async {
  SharedPreferences.setMockInitialValues(prefs);
  final p = await SharedPreferences.getInstance();
  final c = ProviderContainer(
    overrides: [
      prefsProvider.overrideWithValue(p),
      if (fetch != null) featureFetchProvider.overrideWithValue(fetch),
      ...extra,
    ],
  );
  addTearDown(c.dispose);
  return c;
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  test('the app knows the same features as the server', () {
    final server = File('../server/app/features.py').readAsStringSync();
    final keys = RegExp(r'Feature\("([a-z.]+)"').allMatches(server).map((m) => m.group(1)).toSet();
    expect(keys, isNotEmpty);
    expect(AppFeature.values.map((f) => f.key).toSet(), keys);
    // Every platform and AI service has a switch.
    expect(SocialPlatform.values.map(AppFeature.posting).toSet(), hasLength(SocialPlatform.values.length));
    expect(AiService.values.map(AppFeature.ai).toSet(), hasLength(AiService.values.length));
  });

  test('switches: on unless the server said off', () {
    const none = FeatureFlags();
    expect(AppFeature.values.every(none.on), isTrue);
    final flags = FeatureFlags.fromJson({'source.download': false, 'post.x': false, 'junk': 'yes', 'new.thing': true});
    expect(flags.on(AppFeature.sourceDownload), isFalse);
    expect(flags.on(AppFeature.sourceText), isTrue);
    expect(flags.posts(SocialPlatform.x), isFalse);
    expect(flags.posts(SocialPlatform.tiktok), isTrue);
    expect(flags.usesAi(AiService.claude), isTrue);
    expect(FeatureFlags.decode(flags.encode()).values, flags.values);
    expect(FeatureFlags.decode('not json').values, isEmpty);
    expect(FeatureFlags.decode(null).values, isEmpty);
  });

  test('fetching the switches from a server', () async {
    final server = FakeServer(
      (o) => json(200, {
        'features': {'source.download': false, 'edit.zoom': true},
      }),
    );
    final flags = await fetchFeatures('reaction.example.com/', dio: Dio()..httpClientAdapter = server);
    expect(server.asked.single.uri.toString(), 'http://reaction.example.com/v1/features');
    expect(flags.on(AppFeature.sourceDownload), isFalse);
    expect(server.asked.single.headers.containsKey('Authorization'), isFalse);
  });

  test('the switches seen last are kept until the server answers, and when it cannot', () async {
    final asked = <String>[];
    var answer = const FeatureFlags({'source.download': false});
    var fails = false;
    final c = await container(
      prefs: {'featureFlags': jsonEncode({'source.text': false})},
      fetch: (url) async {
        asked.add(url);
        if (fails) throw DioException(requestOptions: RequestOptions(), type: DioExceptionType.connectionTimeout);
        return answer;
      },
    );
    // Before asking: what was saved last time.
    expect(c.read(featureFlagsProvider).on(AppFeature.sourceText), isFalse);

    await c.read(featureFlagsProvider.notifier).refresh();
    expect(asked, [kDefaultServerUrl]); // no server in Settings yet
    final flags = c.read(featureFlagsProvider);
    expect(flags.on(AppFeature.sourceDownload), isFalse);
    expect(flags.on(AppFeature.sourceText), isTrue);
    expect(c.read(prefsProvider).getString('featureFlags'), contains('source.download'));

    // The server asleep or the phone offline: nothing switched off comes back.
    fails = true;
    await c.read(featureFlagsProvider.notifier).refresh();
    expect(c.read(featureFlagsProvider).on(AppFeature.sourceDownload), isFalse);

    // With a server in Settings, that one is asked.
    fails = false;
    answer = const FeatureFlags();
    final settings = c.read(settingsProvider);
    await c.read(settingsProvider.notifier).update(settings.copyWith(serverUrl: 'http://my-mac.local:8787'));
    await c.read(featureFlagsProvider.notifier).refresh();
    expect(asked.last, 'http://my-mac.local:8787');
    expect(c.read(featureFlagsProvider).on(AppFeature.sourceDownload), isTrue);
  });

  test('usage is reported to the server with the token, and not at all without a server', () async {
    final server = FakeServer((o) => json(202, {'ok': true}));
    final api = DownloadApi(baseUrl: 'http://srv', token: 'tok', dio: Dio()..httpClientAdapter = server);
    final noServer = await container(extra: [downloadApiProvider.overrideWithValue(api)]);
    noServer.read(usageReporterProvider).report('export');
    await Future<void>.delayed(Duration.zero);
    expect(server.asked, isEmpty);

    final c = await container(
      prefs: {'serverUrl': 'http://srv', 'token': 'tok'},
      extra: [downloadApiProvider.overrideWithValue(api)],
    );
    c.read(usageReporterProvider).report('post', platform: 'tiktok', ok: false, detail: 'x' * 300);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(server.asked.single.path, '/v1/events');
    expect(server.asked.single.headers['Authorization'], 'Bearer tok');
    final body = server.bodies.single as Map;
    expect(body['kind'], 'post');
    expect(body['platform'], 'tiktok');
    expect(body['ok'], false);
    expect((body['detail'] as String).length, 200);

    // A server that doesn't answer is fine.
    final down = DownloadApi(
      baseUrl: 'http://srv',
      token: 'tok',
      dio: Dio()..httpClientAdapter = FakeServer((o) => json(500, {})),
    );
    final c2 = await container(
      prefs: {'serverUrl': 'http://srv', 'token': 'tok'},
      extra: [downloadApiProvider.overrideWithValue(down)],
    );
    c2.read(usageReporterProvider).report('export');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  });

  testWidgets('a source switched off is not offered', (tester) async {
    final docs = Directory.systemTemp.createTempSync('features_test');
    addTearDown(() => docs.deleteSync(recursive: true));
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    Future<void> openPicker(FeatureFlags flags) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            prefsProvider.overrideWithValue(prefs),
            appPathsProvider.overrideWithValue(AppPaths(docs.path)),
            featureFetchProvider.overrideWithValue((_) async => flags),
          ],
          child: MaterialApp(
            home: Consumer(
              builder: (context, ref, _) => Scaffold(
                body: TextButton(onPressed: () => showSourcePicker(context, ref), child: const Text('New')),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('New'));
      await tester.pumpAndSettle();
    }

    await openPicker(const FeatureFlags());
    expect(find.text('Download from a link'), findsOneWidget);
    expect(find.text('Write something'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await openPicker(const FeatureFlags({'source.download': false, 'source.screen': false}));
    expect(find.text('Download from a link'), findsNothing);
    expect(find.text('Mirror your computer screen'), findsNothing);
    expect(find.text('Write something'), findsOneWidget);
    expect(find.text('Import from Photos'), findsOneWidget);
  });
}
