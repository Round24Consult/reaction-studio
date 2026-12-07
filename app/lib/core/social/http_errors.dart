import 'package:dio/dio.dart';

import 'social_models.dart';

/// Runs one platform request, turning HTTP failures into a readable [SocialException].
Future<T> platformCall<T>(String platform, Future<T> Function() body) async {
  try {
    return await body();
  } on DioException catch (e) {
    final status = e.response?.statusCode;
    final message = platformMessage(e.response?.data);
    final reconnect = status == 401 || (message?.toLowerCase().contains('expired') ?? false);
    if (e.type == DioExceptionType.connectionError || e.type == DioExceptionType.connectionTimeout) {
      throw SocialException("Can't reach $platform. Check your connection.");
    }
    throw SocialException(
      '$platform: ${message ?? 'request failed${status == null ? '' : ' ($status)'}'}',
      needsReconnect: reconnect,
    );
  }
}

/// The error text in the JSON bodies Meta, Google, X and TikTok send back.
String? platformMessage(Object? data) {
  if (data is! Map) return null;
  final error = data['error'];
  if (error is Map) {
    final m = error['error_user_msg'] ?? error['message'];
    if (m is String && m.isNotEmpty) return m;
  }
  if (error is String && data['error_description'] is String) return data['error_description'] as String;
  final detail = data['detail'] ?? data['title'] ?? data['error_description'];
  if (detail is String) return detail;
  final errors = data['errors'];
  if (errors is List && errors.isNotEmpty && errors.first is Map) {
    final m = (errors.first as Map)['message'];
    if (m is String) return m;
  }
  return error is String ? error : null;
}
