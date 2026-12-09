import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../social/http_errors.dart';
import 'elevenlabs_client.dart';

final elevenLabsProvider = Provider<ElevenLabsClient>((ref) => ElevenLabsClient(platformDio()));
