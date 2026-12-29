import 'package:reaction_studio/core/services/secure_store.dart';
import 'package:flutter/services.dart';

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:reaction_composer/reaction_composer.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Mac native probe, preview, thumbnail and export', (
    tester,
  ) async {
    if (!Platform.isMacOS) return;
    const secretKey = 'mac-integration-test-only';
    await appSecureStorage.write(key: secretKey, value: 'test-value');
    expect(await appSecureStorage.read(key: secretKey), 'test-value');
    await appSecureStorage.delete(key: secretKey);
    final devices = await const MethodChannel('reaction_studio/desktop_capture')
        .invokeMapMethod('devices');
    expect(devices?['cameras'], isA<List>());
    // Register after engine startup, not during plugin initialization. On
    // macOS 0 is a failed texture registration, even if devices enumerate.
    expect(devices?['cameraTexture'], isNonZero);
    expect(devices?['screenTexture'], isNonZero);
    expect(devices?['cameraTexture'], isNot(devices?['screenTexture']));
    final devicesAgain = await const MethodChannel(
      'reaction_studio/desktop_capture',
    ).invokeMapMethod('devices');
    expect(devicesAgain?['cameraTexture'], devices?['cameraTexture']);
    expect(devicesAgain?['screenTexture'], devices?['screenTexture']);
    final temp = await Directory.systemTemp.createTemp('rs-mac-test-');
    try {
      final input = '${temp.path}/input.mp4';
      final generated = await Process.run('/opt/homebrew/bin/ffmpeg', [
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'color=c=blue:s=320x240:r=30',
        '-t',
        '2',
        '-an',
        '-c:v',
        'libx264',
        '-pix_fmt',
        'yuv420p',
        input,
      ]);
      expect(generated.exitCode, 0, reason: '${generated.stderr}');
      final composer = ReactionComposer.instance;
      final switched = '${temp.path}/switched.mov';
      await const MethodChannel('reaction_studio/desktop_capture')
          .invokeMethod('testFrames', {'path': switched});
      final switchInfo = await composer.probe(switched);
      expect(switchInfo.width, 320);
      expect(switchInfo.height, 240);
      expect(switchInfo.durationSec, closeTo(2, .1));
      for (final sample in [(0.3, true), (1.5, false)]) {
        final frame = await Process.run('/opt/homebrew/bin/ffmpeg', [
          '-v',
          'error',
          '-ss',
          '${sample.$1}',
          '-i',
          switched,
          '-frames:v',
          '1',
          '-vf',
          'crop=1:1:160:120,format=rgb24',
          '-f',
          'rawvideo',
          '-',
        ], stdoutEncoding: null);
        expect(frame.exitCode, 0);
        final rgb = frame.stdout as List<int>;
        expect(rgb[sample.$2 ? 0 : 2], greaterThan(180));
        expect(rgb[sample.$2 ? 2 : 0], lessThan(60));
      }
      final source = await composer.probe(input);
      expect(source.width, 320);
      expect(source.durationSec, closeTo(2, .1));
      final thumb = await composer.thumbnail(
        input,
        .5,
        '${temp.path}/thumb.jpg',
      );
      expect(await File(thumb).length(), greaterThan(100));
      final request = ExportRequest(
        sourcePath: input,
        cameraPath: input,
        outputPath: '${temp.path}/export.mp4',
        width: 240,
        height: 320,
        fps: 30,
        sourceVolume: 0,
        micVolume: 0,
        panes: [
          PaneSpec(
            content: PaneContent.source,
            x: 0,
            y: 0,
            width: 1,
            height: 1,
            fill: false,
            cornerRadius: 0,
            mirror: false,
          ),
        ],
        segments: [
          SegmentSpec(camStart: 0, camEnd: 2, sourceStart: 0, freeze: false),
        ],
      );
      final preview = await composer.createPreview(request);
      expect(preview, greaterThanOrEqualTo(0));
      await composer.disposePreview(preview);
      final output = await composer.exportVideo('mac-smoke', request);
      final exported = await composer.probe(output);
      expect(exported.width, 240);
      expect(exported.height, 320);
      expect(exported.durationSec, closeTo(2, .15));
    } finally {
      await temp.delete(recursive: true);
    }
  });
}
