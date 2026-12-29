import 'secure_store.dart';
import 'dart:io';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/export_preset.dart';

enum CameraQuality { hd1080, uhd4k }

class AppSettings {
  static String? _macToken;
  static Future<void> initializeSecrets(SharedPreferences prefs) async {
    if (!Platform.isMacOS) return;
    const secure = appSecureStorage;
    var token = await secure.read(key: 'backend.token');
    if (token == null && prefs.containsKey('token')) {
      token = prefs.getString('token') ?? '';
      await secure.write(key: 'backend.token', value: token);
    }
    _macToken = token ?? '';
    await prefs.remove('token');
  }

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
    token: Platform.isMacOS ? (_macToken ?? '') : (prefs.getString('token') ?? ''),
    defaultAspect: AspectPreset.fromName(prefs.getString('defaultAspect')),
    cameraQuality: CameraQuality.values.firstWhere(
      (q) => q.name == prefs.getString('cameraQuality'),
      orElse: () => CameraQuality.hd1080,
    ),
    downloadOnDevice: prefs.getBool('downloadOnDevice') ?? true,
  );

  Future<void> write(SharedPreferences prefs) async {
    await prefs.setString('serverUrl', serverUrl.trim());
    if (Platform.isMacOS) {
      await appSecureStorage.write(key: 'backend.token', value: token.trim());
      _macToken = token.trim();
      await prefs.remove('token');
    } else {
      await prefs.setString('token', token.trim());
    }
    await prefs.setString('defaultAspect', defaultAspect.name);
    await prefs.setString('cameraQuality', cameraQuality.name);
    await prefs.setBool('downloadOnDevice', downloadOnDevice);
  }
}
