import 'package:shared_preferences/shared_preferences.dart';

import '../models/export_preset.dart';

enum CameraQuality { hd1080, uhd4k }

class AppSettings {
  const AppSettings({
    this.serverUrl = '',
    this.token = '',
    this.defaultAspect = AspectPreset.portrait916,
    this.cameraQuality = CameraQuality.hd1080,
    this.downloadOnDevice = true,
  });

  /// Download server on the Mac, e.g. http://my-mac.local:8787
  final String serverUrl;
  final String token;
  final AspectPreset defaultAspect;
  final CameraQuality cameraQuality;

  /// Download on the iPhone first (its own connection) and use the server as a backup.
  final bool downloadOnDevice;

  bool get hasServer => serverUrl.trim().isNotEmpty;

  AppSettings copyWith({
    String? serverUrl,
    String? token,
    AspectPreset? defaultAspect,
    CameraQuality? cameraQuality,
    bool? downloadOnDevice,
  }) => AppSettings(
    serverUrl: serverUrl ?? this.serverUrl,
    token: token ?? this.token,
    defaultAspect: defaultAspect ?? this.defaultAspect,
    cameraQuality: cameraQuality ?? this.cameraQuality,
    downloadOnDevice: downloadOnDevice ?? this.downloadOnDevice,
  );

  static AppSettings read(SharedPreferences prefs) => AppSettings(
    serverUrl: prefs.getString('serverUrl') ?? '',
    token: prefs.getString('token') ?? '',
    defaultAspect: AspectPreset.fromName(prefs.getString('defaultAspect')),
    cameraQuality: CameraQuality.values.firstWhere(
      (q) => q.name == prefs.getString('cameraQuality'),
      orElse: () => CameraQuality.hd1080,
    ),
    downloadOnDevice: prefs.getBool('downloadOnDevice') ?? true,
  );

  Future<void> write(SharedPreferences prefs) async {
    await prefs.setString('serverUrl', serverUrl.trim());
    await prefs.setString('token', token.trim());
    await prefs.setString('defaultAspect', defaultAspect.name);
    await prefs.setString('cameraQuality', cameraQuality.name);
    await prefs.setBool('downloadOnDevice', downloadOnDevice);
  }
}
