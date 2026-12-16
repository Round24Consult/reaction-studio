import 'dart:convert';
import 'dart:io';
import 'dart:math';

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
    final dropped = droppedReason(e);
    if (dropped != null) {
      throw SocialException('The connection to $platform dropped ($dropped). Check your connection and try again.');
    }
    throw SocialException('$platform: ${message ?? failureDetail(e)}', needsReconnect: reconnect);
  }
}

/// Parses JSON replies whatever their content type. Facebook's Graph API labels successful replies
/// `text/javascript`, which Dio leaves as text.
class JsonAnyContentType extends Interceptor {
  static Object? _decode(Object? data) {
    if (data is! String) return data;
    final text = data.trimLeft();
    if (!(text.startsWith('{') || text.startsWith('['))) return data;
    try {
      return jsonDecode(text);
    } on FormatException {
      return data;
    }
  }

  @override
  void onResponse(Response<dynamic> response, ResponseInterceptorHandler handler) {
    response.data = _decode(response.data);
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    final response = err.response;
    if (response != null) response.data = _decode(response.data);
    handler.next(err);
  }
}

/// The client for platform APIs: uploads can take minutes, so no send timeout, and JSON replies
/// are parsed whatever their content type.
Dio platformDio() => Dio(
  BaseOptions(connectTimeout: const Duration(seconds: 20), receiveTimeout: const Duration(minutes: 5)),
)..interceptors.add(JsonAnyContentType());

/// Why the connection broke off before any reply (for example "Connection reset by peer"), or
/// null when the request failed some other way.
String? droppedReason(DioException e) {
  if (e.response != null) return null;
  final cause = e.error;
  if (cause is SocketException) return cause.osError?.message ?? cause.message;
  if (cause is HttpException) return cause.message;
  return null;
}

/// Whether a request got no reply because the connection failed, dropped or timed out, so the
/// same request may go through on another try.
bool connectionFailed(DioException e) {
  if (e.response != null) return false;
  return switch (e.type) {
    DioExceptionType.connectionError ||
    DioExceptionType.connectionTimeout ||
    DioExceptionType.sendTimeout ||
    DioExceptionType.receiveTimeout => true,
    _ => droppedReason(e) != null,
  };
}

/// What went wrong when a platform sent no readable error: the HTTP status, or the kind of
/// network failure and its cause (for example a TLS or connection problem).
String failureDetail(DioException e) {
  final status = e.response?.statusCode;
  if (status != null) {
    final body = e.response?.data;
    // Text as sent, or JSON in a shape [platformMessage] doesn't know, so the reason isn't lost.
    final raw = body is String ? body.trim() : (body is Map || body is List ? jsonEncode(body) : '');
    final text = raw.isEmpty || raw == '{}' ? '' : ': ${raw.substring(0, min(200, raw.length))}';
    return 'request failed ($status$text)';
  }
  final cause = e.error ?? e.message;
  final why = cause == null ? e.type.name : '${e.type.name}, $cause';
  return 'request failed ($why)';
}

/// The error text in the JSON bodies Meta, Google, X and TikTok send back.
String? platformMessage(Object? data) {
  if (data is! Map) return null;
  final error = data['error'];
  if (error is Map) {
    final m = error['error_user_msg'] ?? error['message'];
    if (m is String && m.isNotEmpty) return m;
  }
  // Meta's upload host (rupload.facebook.com) puts its reason in debug_info.
  final debug = data['debug_info'];
  if (debug is Map) {
    final m = debug['message'];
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
