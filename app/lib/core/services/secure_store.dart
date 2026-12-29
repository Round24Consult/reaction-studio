import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// This local Mac build does not share credentials with other applications.
/// macOS login Keychain works without a distribution provisioning profile.
/// iOS continues to use the plugin's default Keychain configuration.
const appSecureStorage = FlutterSecureStorage(
  mOptions: MacOsOptions(usesDataProtectionKeychain: false),
);
