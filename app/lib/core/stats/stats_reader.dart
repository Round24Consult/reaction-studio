import 'package:dio/dio.dart';

import '../social/http_errors.dart';
import '../social/social_models.dart';
import 'stats_models.dart';

/// Reads one login's posts and numbers. Meta's login reads two platforms.
abstract class StatsReader {
  Future<Map<SocialPlatform, PlatformReport>> read(SocialAccount account);
}

/// Notes from the optional parts of a report (insights, audience, comments): one that fails
/// leaves a note and the rest of the report stands.
class ReportNotes {
  ReportNotes(this.platform);

  final String platform;
  final List<String> notes = [];
  bool needsReconnect = false;

  /// Runs an optional part; returns null when it fails.
  Future<T?> part<T>(String what, Future<T> Function() body) async {
    try {
      return await body();
    } on DioException catch (e) {
      note(what, e);
      return null;
    } on StatsException catch (e) {
      e.needsReconnect ? missing(what) : _add('$what: ${e.message}');
      return null;
    }
  }

  /// The login can't read [what]: reconnecting (with the newer permissions) would fix it.
  void missing(String what) {
    needsReconnect = true;
    _add('Reconnect $platform in the app to see $what.');
  }

  void note(String what, DioException e) {
    if (missingPermission(e)) {
      missing(what);
    } else {
      _add('$what: ${platformMessage(e.response?.data) ?? failureDetail(e)}');
    }
  }

  void _add(String text) {
    if (!notes.contains(text) && notes.length < 20) notes.add(text);
  }
}

class StatsException implements Exception {
  StatsException(this.message, {this.needsReconnect = false});

  final String message;
  final bool needsReconnect;

  @override
  String toString() => message;
}

/// Whether the platform refused because the login lacks a permission or has expired.
bool missingPermission(DioException e) {
  final status = e.response?.statusCode;
  if (status == 401) return true;
  final data = e.response?.data;
  if (data is Map && data['error'] is Map) {
    final code = (data['error'] as Map)['code'];
    // Meta: 10 and 200-299 are permission errors, 190 an expired or revoked token.
    if (code == 10 || code == 190 || (code is int && code >= 200 && code < 300 && status != null && status >= 400)) {
      return true;
    }
    // TikTok.
    if (code == 'scope_not_authorized' || code == 'access_token_invalid' || code == 'scope_permission_missed') {
      return true;
    }
  }
  final message = (platformMessage(data) ?? '').toLowerCase();
  return status == 403 &&
      (message.contains('permission') || message.contains('scope') || message.contains('insufficient'));
}

/// The whole report failed: why, in a sentence, and whether reconnecting would help.
PlatformReport failedReport(String platform, Object error) {
  if (error is DioException) {
    if (missingPermission(error)) {
      return PlatformReport.failed(
        '$platform refused the login (${platformMessage(error.response?.data) ?? 'permission missing'}). '
        'Reconnect it in the app.',
        needsReconnect: true,
      );
    }
    if (error.type == DioExceptionType.connectionError || error.type == DioExceptionType.connectionTimeout) {
      return PlatformReport.failed("Couldn't reach $platform.");
    }
    return PlatformReport.failed('$platform: ${platformMessage(error.response?.data) ?? failureDetail(error)}');
  }
  if (error is SocialException) return PlatformReport.failed(error.message, needsReconnect: error.needsReconnect);
  if (error is StatsException) return PlatformReport.failed(error.message, needsReconnect: error.needsReconnect);
  return PlatformReport.failed('$platform: $error');
}

/// GETs JSON from a platform.
Future<Map<String, dynamic>> getJson(
  Dio http,
  String url, {
  Map<String, dynamic>? query,
  Map<String, String>? headers,
}) async {
  final r = await http.get<dynamic>(
    url,
    queryParameters: query,
    options: Options(headers: headers),
  );
  final data = r.data;
  return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
}

List<Map<String, dynamic>> listOf(Object? value) => [
  for (final item in value is List ? value : const [])
    if (item is Map) Map<String, dynamic>.from(item),
];

/// Runs [body] over [items], [width] at a time, keeping the order.
Future<List<R>> inBatches<T, R>(List<T> items, Future<R> Function(T item) body, {int width = 5}) async {
  final out = <R>[];
  for (var i = 0; i < items.length; i += width) {
    out.addAll(await Future.wait(items.skip(i).take(width).map(body)));
  }
  return out;
}

/// A caption's first line, for a post's title.
String? firstLine(String? text, {int max = 140}) {
  if (text == null) return null;
  final line = text.trim().split('\n').first.trim();
  if (line.isEmpty) return null;
  return line.length > max ? '${line.substring(0, max - 1)}…' : line;
}
