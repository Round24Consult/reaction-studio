import 'package:camera/camera.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/core/export_builder.dart';
import 'package:reaction_studio/core/models/export_preset.dart';
import 'package:reaction_studio/core/models/layout_spec.dart';
import 'package:reaction_studio/core/models/reaction_project.dart';
import 'package:reaction_studio/core/models/source_item.dart';
import 'package:reaction_studio/core/models/take_edit.dart';
import 'package:reaction_studio/core/models/timeline_event.dart';
import 'package:reaction_studio/features/studio/recording_controller.dart';
import 'package:reaction_studio/features/studio/studio_take.dart';

class _Camera extends Fake implements CameraController {
  int starts = 0;

  @override
  Future<void> startVideoRecording({onLatestImageAvailable? onAvailable, bool enablePersistentRecording = true}) async {
    starts++;
  }

  @override
  Future<XFile> stopVideoRecording() async => XFile('camera.mov');
}

class _Composer extends Fake implements ReactionComposer {
  @override
  Future<void> configureRecordingAudioSession() async {}
}

const _events = [
  TimelineEvent(0, TimelineEventType.play, 0),
  TimelineEvent(2, TimelineEventType.pause, 2),
  TimelineEvent(3, TimelineEventType.play, 2),
];

ReactionProject _savedTake(String? origin, LayoutType layout) {
  final take = studioTake(
    id: 'take',
    source: origin == null
        ? null
        : SourceItem(
            id: 'source',
            title: 'Clip',
            file: 'sources/clip.mp4',
            duration: 53,
            width: 900,
            height: 720,
            fps: 30,
            origin: origin,
            createdAt: DateTime.utc(2026),
          ),
    cameraFile: 'projects/take/camera.mov',
    camera: MediaInfo(durationSec: 8, width: 1080, height: 1920, fps: 60, hasAudio: true),
    aspect: AspectPreset.portrait916,
    layout: LayoutSpec(type: layout, mirrorCamera: true),
    events: _events,
    edit: const TakeEdit(sourceZoom: ZoomTrack([ZoomKey(0, ZoomValue(scale: 2))])),
  );
  return ReactionProject.fromJson(take.toJson());
}

ExportRequest _export(ReactionProject project, AspectPreset shape) => buildExportRequest(
  project: project,
  aspect: shape,
  spec: project.layoutFor(shape),
  sourcePath: project.sourceFile,
  cameraPath: project.cameraFile,
  outputPath: 'out.mp4',
);

void main() {
  for (final origin in [null, 'lyrics', 'files']) {
    test('Camera only with ${origin ?? "no source"} exports only camera and mic in every shape', () {
      final project = _savedTake(origin, LayoutType.cameraOnly);
      expect(project.standalone, origin == null);
      expect(project.events, origin == null ? isEmpty : _events);
      for (final shape in AspectPreset.values) {
        final request = _export(project, shape);
        expect(request.panes.single.content, PaneContent.camera, reason: shape.name);
        expect(request.panes.single.mirror, isTrue);
        expect(request.sourceVolume, 0);
        expect(request.micVolume, 1);
        expect(request.overlays, isEmpty);
        expect(request.captions, isNull);
        if (origin == null) {
          // Native composition recognises a single track by matching paths and no segments.
          expect(request.sourcePath, request.cameraPath);
          expect(request.segments, isEmpty);
          expect(request.sourceZoom, isEmpty);
          expect(request.fps, 60);
        } else {
          // A reaction can still be switched back to a split in the editor.
          expect(request.sourcePath, 'sources/clip.mp4');
          expect(request.segments.any((s) => s.freeze), isTrue);
        }
      }
    });
  }

  for (final origin in ['lyrics', 'files']) {
    test('a split with $origin keeps the source visible and its original mix', () {
      final project = _savedTake(origin, LayoutType.splitVertical);
      final request = _export(project, project.aspect);
      expect(request.panes.map((p) => p.content), [PaneContent.source, PaneContent.camera]);
      expect(request.sourceVolume, origin == 'lyrics' ? 0 : 0.8);
      expect(request.micVolume, 1);
      expect(request.sourceZoom!.single.scale, 2);
    });
  }

  group('recording countdown', () {
    late _Camera camera;
    late RecordingController controller;
    setUp(() {
      camera = _Camera();
      controller = RecordingController(camera: camera, player: null, composer: _Composer());
    });
    tearDown(() => controller.dispose());

    for (final seconds in [null, 5, 0]) {
      testWidgets('starts once after ${seconds ?? "the default 3"} seconds', (tester) async {
        final pending = seconds == null ? controller.start() : controller.start(countdownSeconds: seconds);
        for (var left = seconds ?? 3; left > 0; left--) {
          expect(controller.state, RecState.countdown);
          expect(controller.countdown, left);
          expect(camera.starts, 0);
          await tester.pump(const Duration(seconds: 1));
        }
        await tester.pump();
        expect(controller.state, RecState.recording);
        expect(camera.starts, 1);
        expect(controller.countdown, 0);
        await pending;
        final result = await controller.stop();
        expect(result!.events, isEmpty);
      });
    }

    testWidgets('cancelling a countdown never starts the camera', (tester) async {
      final pending = controller.start(countdownSeconds: 5);
      await tester.pump(const Duration(seconds: 1));
      controller.cancelCountdown();
      await tester.pump(const Duration(seconds: 5));
      await pending;
      expect(camera.starts, 0);
      expect(controller.state, RecState.idle);
      expect(controller.countdown, 0);
    });
  });
}
