import 'package:dio/dio.dart';

import '../ai/ai_services.dart';
import '../social/http_errors.dart';
import 'stats_models.dart';

/// What's left on each AI key you added. Only the numbers go to the dashboard, never the keys.
class AiBalances {
  AiBalances(this.http);

  final Dio http;

  Future<List<KeyBalance>> read(Map<AiService, String> keys) =>
      Future.wait([for (final e in keys.entries) one(e.key, e.value)]);

  Future<KeyBalance> one(AiService service, String key) async {
    try {
      return switch (service) {
        AiService.elevenLabs => await elevenLabs(key),
        AiService.heyGen => await heyGen(key),
        AiService.fal => await fal(key),
        AiService.claude => const KeyBalance(
          service: 'claude',
          label: 'Claude',
          url: 'https://platform.claude.com/settings/billing',
        ),
        AiService.acrCloud => const KeyBalance(
          service: 'acrcloud',
          label: 'ACRCloud',
          url: 'https://console.acrcloud.com/',
        ),
      };
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      final why = status == 401 || status == 403
          ? (service == AiService.fal
                ? "This key can't read billing: a fal key with Read-only or Billing access can."
                : "This key can't read its balance.")
          : (platformMessage(e.response?.data) ?? failureDetail(e));
      return KeyBalance(service: service.name.toLowerCase(), label: service.title, error: why);
    }
  }

  /// ElevenLabs counts characters (shown as credits on its site) per billing month.
  Future<KeyBalance> elevenLabs(String key) async {
    final r = await http.get<dynamic>(
      'https://api.elevenlabs.io/v1/user/subscription',
      options: Options(headers: {'xi-api-key': key}),
    );
    final d = r.data is Map ? r.data as Map : const {};
    final used = (d['character_count'] as num?)?.toDouble();
    final limit = (d['character_limit'] as num?)?.toDouble();
    final reset = d['next_character_count_reset_unix'] as num?;
    return KeyBalance(
      service: 'elevenlabs',
      label: 'ElevenLabs',
      plan: d['tier'] as String?,
      used: used,
      limit: limit,
      remaining: used != null && limit != null ? (limit - used).clamp(0, limit) : null,
      unit: 'credits',
      resetsAt: reset == null ? null : DateTime.fromMillisecondsSinceEpoch((reset * 1000).round()),
      url: 'https://elevenlabs.io/app/subscription',
    );
  }

  /// HeyGen's quota is 60 to a credit.
  Future<KeyBalance> heyGen(String key) async {
    final r = await http.get<dynamic>(
      'https://api.heygen.com/v2/user/remaining_quota',
      options: Options(headers: {'X-Api-Key': key}),
    );
    final data = r.data is Map ? (r.data as Map)['data'] : null;
    final quota = data is Map ? data['remaining_quota'] as num? : null;
    return KeyBalance(
      service: 'heygen',
      label: 'HeyGen',
      remaining: quota == null ? null : quota / 60,
      unit: 'credits',
      url: 'https://app.heygen.com/settings?nav=API',
    );
  }

  /// fal's credit balance, for keys allowed to read billing.
  Future<KeyBalance> fal(String key) async {
    final r = await http.get<dynamic>(
      'https://api.fal.ai/v1/account/billing',
      queryParameters: {'expand': 'credits'},
      options: Options(headers: {'Authorization': 'Key $key'}),
    );
    final credits = r.data is Map ? (r.data as Map)['credits'] : null;
    return KeyBalance(
      service: 'fal',
      label: 'fal.ai',
      remaining: credits is Map ? (credits['current_balance'] as num?)?.toDouble() : null,
      unit: credits is Map ? (credits['currency'] as String? ?? 'USD') : null,
      url: 'https://fal.ai/dashboard/billing',
    );
  }
}
