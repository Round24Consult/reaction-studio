/// A paid AI service refused or failed, in words to show. [needsKey]: the key is missing or
/// wasn't accepted, so the fix is in Settings → AI services.
class AiException implements Exception {
  AiException(this.message, {this.needsKey = false});

  final String message;
  final bool needsKey;

  @override
  String toString() => message;
}
