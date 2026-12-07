// Pigeon definition for the screen mirror plugin.
// Regenerate: dart run pigeon --input pigeons/mirror_api.dart
import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/src/messages.g.dart',
    swiftOut: 'ios/screen_mirror/Sources/screen_mirror/Messages.g.swift',
    dartPackageName: 'screen_mirror',
  ),
)
enum MirrorState {
  /// Not listening.
  stopped,

  /// Listening for the Mac helper.
  listening,

  /// A Mac the user hasn't allowed yet asks to connect: answer with respond().
  pending,

  /// Showing the Mac's screen.
  connected,
}

class MirrorStatus {
  MirrorStatus({required this.state, this.name, this.width, this.height, this.usb});
  MirrorState state;

  /// The Mac's name (pending and connected).
  String? name;

  /// The picture size in pixels (connected).
  int? width;
  int? height;

  /// Connected over the USB cable rather than Wi-Fi.
  bool? usb;
}

class MirrorRecording {
  MirrorRecording({required this.path, required this.duration, required this.startOffset});
  String path;

  /// Seconds.
  double duration;

  /// Seconds from startRecording to the file's first frame.
  double startOffset;
}

@HostApi()
abstract class MirrorHostApi {
  /// Starts listening for the Mac helper (USB tunnel and Bonjour). Macs named in [trustedNames]
  /// connect without asking. Returns the texture id of the live view.
  int start(List<String> trustedNames);

  /// Stops listening and drops the connection.
  void stop();

  /// Answers a pending connection.
  void respond(bool allow);

  MirrorStatus status();

  /// Starts writing the screen to [path] (MP4). Fails when no Mac is connected.
  void startRecording(String path);

  @async
  MirrorRecording stopRecording();

  /// Seconds of screen recorded so far.
  double recordedSeconds();
}

@FlutterApi()
abstract class MirrorFlutterApi {
  void onStatus(MirrorStatus status);
}
