import '../services/secure_store.dart';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'social_models.dart';

/// PKCE (RFC 7636): a random verifier and its S256 challenge.
class Pkce {
  Pkce._(this.verifier, this.challenge);

  factory Pkce.generate([Random? random]) {
    final r = random ?? Random.secure();
    final verifier = base64UrlEncode(List<int>.generate(48, (_) => r.nextInt(256))).replaceAll('=', '');
    return Pkce._(verifier, challengeFor(verifier));
  }

  final String verifier;
  final String challenge;

  static String challengeFor(String verifier) =>
      base64UrlEncode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', '');
}

/// A random value tying a login's redirect to the request that started it.
String newState(String service, [Random? random]) {
  final r = random ?? Random.secure();
  return '$service-${base64UrlEncode(List<int>.generate(18, (_) => r.nextInt(256))).replaceAll('=', '')}';
}

/// The authorization code from a login redirect, after checking its state.
String codeFrom(Uri callback, String expectedState) {
  final q = callback.queryParameters;
  final error = q['error_description'] ?? q['error_message'] ?? q['error'];
  if (error != null) throw SocialException('The login was not completed: $error');
  if (q['state'] != expectedState) throw SocialException('The login answer did not match. Try again.');
  final code = q['code'];
  if (code == null || code.isEmpty) throw SocialException('The login did not return a code.');
  return code;
}

/// Opens a platform's login page in the system's secure browser sheet and returns the URL it
/// redirects to (ASWebAuthenticationSession on iOS).
class WebAuth {
  const WebAuth();

  static const _channel = MethodChannel('reaction_studio/web_auth');

  Future<Uri> authenticate(Uri url, {required String callbackScheme}) async {
    try {
      final result = await _channel.invokeMethod<String>('authenticate', {
        'url': url.toString(),
        'callbackScheme': callbackScheme,
      });
      return Uri.parse(result!);
    } on PlatformException catch (e) {
      if (e.code == 'cancelled') throw SocialException('Login cancelled.');
      throw SocialException(e.message ?? 'The login could not open.');
    }
  }
}

/// Connected logins in the Keychain (one entry per service).
class SocialTokenStore {
  SocialTokenStore([FlutterSecureStorage? storage]) : _storage = storage ?? appSecureStorage;

  final FlutterSecureStorage _storage;
  static String _key(SocialService s) => 'social.${s.name}';

  Future<Map<SocialService, SocialAccount>> readAll() async {
    final out = <SocialService, SocialAccount>{};
    for (final s in SocialService.values) {
      final raw = await _storage.read(key: _key(s));
      if (raw == null) continue;
      try {
        out[s] = SocialAccount.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      } catch (_) {
        await _storage.delete(key: _key(s));
      }
    }
    return out;
  }

  static Future<void> _writes = Future.value();
  static const _connectionsKey = 'social.connections.v2';

  Future<List<SocialAccount>> connections() async {
    final raw = await _storage.read(key: _connectionsKey);
    if (raw != null) {
      return [for (final j in jsonDecode(raw) as List) SocialAccount.fromJson(Map<String,dynamic>.from(j))];
    }
    return (await readAll()).values.toList();
  }

  Future<void> _change(Future<void> Function() work) {
    final next = _writes.then((_)=>work());
    _writes = next.catchError((_) {});
    return next;
  }

  Future<void> save(SocialAccount account) => _change(() async {
    final accounts = await connections();
    accounts.removeWhere((a)=>a.connectionId == account.connectionId ||
      (a.service == account.service && a.name == account.name && a.str('channelId') == null && account.str('channelId') != null));
    accounts.add(account);
    await _storage.write(key: _connectionsKey, value: jsonEncode(accounts.map((a)=>a.toJson()).toList()));
    // Keep the legacy service selection readable by older app versions and dashboard code.
    await _storage.write(key: _key(account.service), value: jsonEncode(account.toJson()));
  });

  Future<void> removeConnection(String id) => _change(() async {
    final accounts = await connections();
    final removed = accounts.where((a)=>a.connectionId == id).firstOrNull;
    accounts.removeWhere((a)=>a.connectionId == id);
    await _storage.write(key: _connectionsKey, value: jsonEncode(accounts.map((a)=>a.toJson()).toList()));
    if (removed != null) {
      final replacement = accounts.where((a)=>a.service == removed.service).lastOrNull;
      if (replacement == null) { await _storage.delete(key: _key(removed.service)); }
      else { await _storage.write(key: _key(removed.service), value: jsonEncode(replacement.toJson())); }
    }
  });

  Future<void> delete(SocialService service) => _change(() async {
    final accounts = await connections();
    accounts.removeWhere((a)=>a.service == service);
    await _storage.write(key: _connectionsKey, value: jsonEncode(accounts.map((a)=>a.toJson()).toList()));
    await _storage.delete(key: _key(service));
  });
}
