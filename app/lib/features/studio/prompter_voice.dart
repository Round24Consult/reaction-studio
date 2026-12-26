import 'package:flutter/services.dart';

/// Requests access only when the user turns on voice following. Recognition
/// starts separately, once the camera is recording and the prompt is playing.
class PrompterVoice {
  static const _channel = MethodChannel('reaction_studio/prompter_voice');

  static Future<String?> _request(String method) async {
    try {
      if (await _channel.invokeMethod<bool>(method) == true) return null;
    } on PlatformException catch (e) {
      return e.message ?? 'Speech recognition is unavailable.';
    } on MissingPluginException {
      // Only the iPhone studio supports live recognition.
    }
    return 'On-device speech recognition is unavailable.';
  }

  static Future<String?> authorize() => _request('authorize');

  int _session = 0;
  bool _active = false;

  Future<void> start({required void Function(String) transcript, required void Function(String) unavailable}) async {
    if (_active) return;
    _active = true;
    final session = ++_session;
    _channel.setMethodCallHandler((call) async {
      if (_session != session) return;
      switch (call.method) {
        case 'transcript':
          transcript(call.arguments as String);
        case 'unavailable':
          unavailable(call.arguments as String);
      }
    });
    final error = await _request('start');
    if (_session == session && error != null) unavailable(error);
  }

  Future<void> stop() async {
    if (!_active) return;
    _active = false;
    _session++;
    _channel.setMethodCallHandler(null);
    await _request('stop');
  }
}
