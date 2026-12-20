import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/core/models/export_preset.dart';
import 'package:reaction_studio/core/models/layout_spec.dart';
import 'package:reaction_studio/core/models/reaction_project.dart';
import 'package:reaction_studio/core/models/source_item.dart';
import 'package:reaction_studio/core/providers.dart';
import 'package:reaction_studio/core/services/app_paths.dart';
import 'package:reaction_studio/core/services/video_import.dart';
import 'package:reaction_studio/features/library/video_workflow.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Composer extends Fake implements ReactionComposer {
  double duration = 4;
  @override
  Future<MediaInfo> probe(String path) async => MediaInfo(
    durationSec: duration,
    width: 1080,
    height: 1350,
    fps: double.nan,
    hasAudio: false,
  );
  @override
  Future<String> thumbnail(
    String path,
    double atSec,
    String outputPath,
  ) async => throw Exception('missing poster');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('owned files', () {
    late AppPaths paths;
    late File input;
    late _Composer composer;
    late VideoImport importer;
    setUp(() async {
      paths = AppPaths(
        (await Directory.systemTemp.createTemp('video-import')).path,
      );
      input = await File(paths.abs('original.MOV')).writeAsString('fixture');
      composer = _Composer();
      importer = VideoImport(paths, composer);
    });
    tearDown(() async {
      await Directory(paths.documents).delete(recursive: true);
    });
    test('takes survive round trip and shape changes without forcing a second track', () async {
      late ReactionProject saved;
      await importer.save(
        input.path,
        title: 'clip',
        saveProject: (v) async {
          saved = v;
        },
      );
      final project = ReactionProject.fromJson(saved.toJson());
      expect(project.sourceFps, 30);
      expect(project.aspect, AspectPreset.portrait45);
      expect(project.thumbFile, isNull);
      expect(project.hasSourceVideo, isFalse);
      for (final shape in AspectPreset.values) {
        final layout = project.copyWith(aspect: shape).layoutFor(shape);
        expect(layout.type, LayoutType.cameraOnly);
        expect(layout.cameraFill, isFalse);
      }
      expect(
        ReactionProject.fromJson(saved.toJson()..remove('standalone'))
            .standalone,
        isFalse,
      );
      await input.delete();
      expect(
        await File(paths.abs(project.cameraFile)).readAsString(),
        'fixture',
      );
    });
    test('rollback failed save and reject corrupt media without deleting originals', () async {
      for (final duration in [0.0, -1.0, double.infinity, double.nan, 3.0]) {
        composer.duration = duration;
        await expectLater(
          importer.save(
            input.path,
            title: 'clip',
            saveProject: (_) async =>
                throw const FileSystemException('disk full'),
          ),
          throwsA(
            duration == 3 ? isA<FileSystemException>() : isA<FormatException>(),
          ),
        );
        expect(Directory(paths.projectsDir).listSync(), isEmpty);
        expect(await input.exists(), isTrue);
      }
    });
    test(
      'face pass preserves the screen as a playable library source',
      () async {
        late SourceItem source;
        await importer.save(
          input.path,
          title: 'test',
          saveProject: (_) async => fail('wrong path'),
          saveForFaceCamera: (s) async {
            source = s;
          },
        );
        expect(SourceItem.fromJson(source.toJson()).isPhoneRecording, isTrue);
        expect(await File(paths.abs(source.file)).exists(), isTrue);
        expect(await input.exists(), isTrue);
      },
    );
  });

  const channel = MethodChannel('reaction_studio/phone_screen');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  Future<void> open(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          prefsProvider.overrideWithValue(prefs),
          appPathsProvider.overrideWithValue(AppPaths('/tmp/rs-fake-library')),
        ],
        child: const MaterialApp(home: VideoWorkflow(tutorial: true)),
      ),
    );
    await tester.pump();
  }

  testWidgets('older phones offer Control Center and both import options', (
    tester,
  ) async {
    await open(tester);
    expect(find.text('Record with Control Center'), findsOneWidget);
    expect(find.text('Choose from Photos'), findsOneWidget);
    expect(find.text('Choose from Files'), findsOneWidget);
    expect(find.text('Record screen'), findsNothing);
  });

  testWidgets('picker cancel, stop, camera toggle, and confirmed discard', (
    tester,
  ) async {
    String state = 'idle';
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'start') state = 'choosing';
      if (call.method == 'stop') state = 'finishing';
      if (call.method == 'clear') state = 'idle';
      return {'available': true, 'state': state, 'path': 'test.mp4'};
    });
    await open(tester);
    await tester.tap(find.text('Record screen'));
    await tester.pump();
    state = 'idle';
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    await tester.tap(find.text('Record screen'));
    await tester.pump();
    state = 'recording';
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    expect(find.text('Choose from Files'), findsNothing);
    await tester.tap(find.text('Stop recording'));
    await tester.pump();
    state = 'ready';
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    expect(find.text('Edit recording'), findsOneWidget);
    await tester.tap(find.byType(SwitchListTile));
    await tester.pumpAndSettle();
    expect(find.text('Open face camera'), findsOneWidget);
    await tester.tap(find.text('Discard recording'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep'));
    await tester.pumpAndSettle();
    expect(state, 'ready');
    await tester.tap(find.text('Discard recording'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(state, 'idle');
  });
}
