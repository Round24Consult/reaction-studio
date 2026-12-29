import '../services/secure_store.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Paid services you can connect with your own API key. Tools that need one ask for it and
/// stay off until it's added. Keys stay in this iPhone's Keychain and go only to their own
/// service.
enum AiService {
  elevenLabs(
    title: 'ElevenLabs',
    uses: 'Natural voices, sound effects and music from a description, and cleaning up your voice.',
    keyUrl: 'https://elevenlabs.io/app/developers/api-keys',
    hint: 'sk_…',
  ),
  fal(
    title: 'fal.ai',
    uses: 'Create and edit pictures and videos, or separate source vocals from backing instruments.',
    keyUrl: 'https://fal.ai/dashboard/keys',
    hint: 'key-id:key-secret',
  ),
  claude(
    title: 'Claude',
    uses: 'Writes post captions, titles and hashtags on iPhones without Apple Intelligence.',
    keyUrl: 'https://platform.claude.com/keys/api-keys',
    hint: 'sk-ant-…',
  ),
  heyGen(
    title: 'HeyGen',
    uses: 'An AI avatar that says your script, added to the video.',
    keyUrl: 'https://platform.heygen.com/api-keys',
    hint: 'Your HeyGen API key',
  ),
  acrCloud(
    title: 'ACRCloud',
    uses: 'Identify recordings and show possible melodies when your ACRCloud project returns humming matches.',
    keyUrl: 'https://console.acrcloud.com/',
    hint: 'Host, access key and secret of an audio recognition project',
  );

  const AiService({required this.title, required this.uses, required this.keyUrl, required this.hint});

  final String title;

  /// What the key turns on, in the app's words.
  final String uses;

  /// Where you make a key.
  final String keyUrl;
  final String hint;
}

/// The keys you've added, in the Keychain (one entry per service).
class AiKeyStore {
  AiKeyStore([FlutterSecureStorage? storage]) : _storage = storage ?? appSecureStorage;

  final FlutterSecureStorage _storage;
  static String _key(AiService s) => 'ai.${s.name}';

  Future<Map<AiService, String>> readAll() async {
    final out = <AiService, String>{};
    for (final s in AiService.values) {
      final v = await _storage.read(key: _key(s));
      if (v != null && v.isNotEmpty) out[s] = v;
    }
    return out;
  }

  Future<void> save(AiService service, String key) => _storage.write(key: _key(service), value: key.trim());

  Future<void> delete(AiService service) => _storage.delete(key: _key(service));
}

/// The last characters of a key, for showing which one is set.
String keyTail(String key) => key.length <= 4 ? '••••' : '••••${key.substring(key.length - 4)}';

final aiKeyStoreProvider = Provider<AiKeyStore>((ref) => AiKeyStore());

/// The keys you've added. Read through this so every screen sees a change at once.
final aiKeysProvider = AsyncNotifierProvider<AiKeysNotifier, Map<AiService, String>>(AiKeysNotifier.new);

class AiKeysNotifier extends AsyncNotifier<Map<AiService, String>> {
  @override
  Future<Map<AiService, String>> build() => ref.read(aiKeyStoreProvider).readAll();

  Future<void> save(AiService service, String key) async {
    await ref.read(aiKeyStoreProvider).save(service, key);
    state = AsyncData({...?state.value, service: key.trim()});
  }

  Future<void> remove(AiService service) async {
    await ref.read(aiKeyStoreProvider).delete(service);
    state = AsyncData({...?state.value}..remove(service));
  }
}
