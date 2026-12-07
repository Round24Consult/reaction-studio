import 'dart:async';

import 'src/messages.g.dart';

export 'src/messages.g.dart' show MirrorHostApi, MirrorRecording, MirrorState, MirrorStatus;

/// Shows a Mac screen sent by the rv24-mirror helper (USB or Wi-Fi) and records it.
///
/// There is one native receiver, so use one instance (see [instance]).
class ScreenMirror implements MirrorFlutterApi {
  ScreenMirror({MirrorHostApi? api}) : _api = api ?? MirrorHostApi() {
    MirrorFlutterApi.setUp(this);
  }

  static final ScreenMirror instance = ScreenMirror();

  final MirrorHostApi _api;
  final StreamController<MirrorStatus> _statuses = StreamController<MirrorStatus>.broadcast();
  MirrorStatus _status = MirrorStatus(state: MirrorState.stopped);

  /// The latest status.
  MirrorStatus get status => _status;

  /// Status changes: listening, a Mac asking to connect, connected, disconnected.
  Stream<MirrorStatus> get statuses => _statuses.stream;

  /// Starts listening and returns the texture id for a `Texture` widget showing the screen.
  Future<int> start({List<String> trustedMacs = const []}) => _api.start(trustedMacs);

  Future<void> stop() async {
    await _api.stop();
    onStatus(MirrorStatus(state: MirrorState.stopped));
  }

  /// Allows or declines the Mac that is asking to connect.
  Future<void> respond({required bool allow}) => _api.respond(allow);

  Future<void> startRecording(String path) => _api.startRecording(path);

  Future<MirrorRecording> stopRecording() => _api.stopRecording();

  Future<double> recordedSeconds() => _api.recordedSeconds();

  @override
  void onStatus(MirrorStatus status) {
    _status = status;
    _statuses.add(status);
  }
}
