import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/models/source_item.dart';
import 'package:reaction_studio/core/providers.dart';
import 'package:reaction_studio/features/studio/studio_screen.dart';
import 'package:screen_mirror/screen_mirror.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FakeMirrorApi implements MirrorHostApi {
  List<String>? trusted;
  final calls = <String>[];

  @override
  Future<int> start(List<String> trustedNames) async {
    trusted = trustedNames;
    calls.add('start');
    return 7;
  }

  @override
  Future<void> stop() async => calls.add('stop');

  @override
  Future<void> respond(bool allow) async => calls.add('respond $allow');

  @override
  Future<MirrorStatus> status() async => MirrorStatus(state: MirrorState.listening);

  @override
  Future<void> startRecording(String path) async => calls.add('record $path');

  @override
  Future<MirrorRecording> stopRecording() async =>
      MirrorRecording(path: '/tmp/screen.mp4', duration: 4, startOffset: 0.04);

  @override
  Future<double> recordedSeconds() async => 2.5;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the mirror passes trusted Macs, reports status and forwards answers', () async {
    final api = FakeMirrorApi();
    final mirror = ScreenMirror(api: api);
    final seen = <MirrorState>[];
    final sub = mirror.statuses.listen((s) => seen.add(s.state));

    expect(await mirror.start(trustedMacs: ['Studio Mac']), 7);
    expect(api.trusted, ['Studio Mac']);
    mirror.onStatus(MirrorStatus(state: MirrorState.pending, name: 'Studio Mac'));
    await mirror.respond(allow: true);
    mirror.onStatus(
      MirrorStatus(state: MirrorState.connected, name: 'Studio Mac', width: 1920, height: 1200, usb: true),
    );
    await mirror.stop();
    await Future<void>.delayed(Duration.zero);

    expect(api.calls, ['start', 'respond true', 'stop']);
    expect(seen, [MirrorState.pending, MirrorState.connected, MirrorState.stopped]);
    expect(mirror.status.state, MirrorState.stopped);
    await sub.cancel();
  });

  test('allowed Macs are remembered', () async {
    SharedPreferences.setMockInitialValues({});
    final trusted = TrustedMacs(await SharedPreferences.getInstance());
    expect(trusted.names, isEmpty);
    await trusted.add('Studio Mac');
    await trusted.add('Studio Mac');
    await trusted.add('Laptop');
    expect(trusted.names, ['Studio Mac', 'Laptop']);
  });

  test('screen recordings are named after when they were made', () {
    expect(screenRecordingStamp(DateTime(2026, 12, 7, 18, 4)), '7 Dec, 18:04');
  });

  test('a recorded screen is marked as one, and survives a round trip', () {
    final item = SourceItem(
      id: 'a',
      title: 'Screen recording, 7 Dec, 18:04',
      file: 'sources/a.mp4',
      duration: 30,
      width: 1920,
      height: 1200,
      fps: 30,
      origin: 'screen',
      createdAt: DateTime(2026, 12, 7),
    );
    expect(item.isScreenRecording, isTrue);
    expect(item.isImage, isFalse);
    expect(SourceItem.fromJson(item.toJson()).isScreenRecording, isTrue);
  });
}
