import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../services/download_api.dart';
import 'oauth.dart';
import 'social_config.dart';
import 'social_models.dart';

/// What to post.
class PublishRequest {
  const PublishRequest({
    required this.path,
    required this.facts,
    required this.caption,
    this.title = '',
    this.youtubePrivacy = 'public',
    this.coverPath,
    this.coverBytes,
    this.coverUrl,
    this.coverAtMs,
    this.checkpoint,
  });

  final String path;
  final VideoFacts facts;

  /// Caption, description or post text.
  final String caption;

  /// YouTube title (the caption's first line when empty).
  final String title;

  /// 'public', 'unlisted' or 'private'.
  final String youtubePrivacy;

  /// The local JPEG selected for this destination.
  final String? coverPath;

  /// Verified queue image held only for this upload. Never serialize its bytes.
  final Uint8List? coverBytes;

  /// Short-lived HTTPS link for Instagram. Never persist or log this value.
  final String? coverUrl;

  /// Where the cover frame is in the video, for platforms that pick a frame (Instagram).
  final int? coverAtMs;

  final Future<void> Function(String kind, String id)? checkpoint;
}

/// Lets the user pick one of several Facebook Pages; returns its index.
typedef ChoosePage = Future<int?> Function(List<String> names);

/// Login and posting for one service.
abstract class SocialClient {
  SocialClient({required this.http, required this.webAuth, required this.server});

  /// For platform APIs (no base URL, no server token).
  final Dio http;
  final WebAuth webAuth;

  /// Your download server, for the login steps that need an app secret.
  final DownloadApi server;

  SocialService get service;

  Future<SocialAccount> connect(SocialConfig config, {ChoosePage? choosePage});

  /// Returns the account with a working access token (refreshing it if needed).
  Future<SocialAccount> fresh(SocialAccount account, SocialConfig config) async => account;

  Future<PublishOutcome> publish(
    SocialPlatform platform,
    SocialAccount account,
    PublishRequest request,
    void Function(double progress) onProgress,
  );

  /// Streams a file as a request body.
  static Stream<List<int>> body(String path, [int? start, int? end]) => File(path).openRead(start, end);

  static int seconds(Object? value) => value is int ? value : int.tryParse('$value') ?? 3600;

  static int expiry(Object? expiresIn) =>
      DateTime.now().add(Duration(seconds: seconds(expiresIn))).millisecondsSinceEpoch;

  /// Waits [every] between calls of [check] until it returns non-null, up to [timeout].
  static Future<T> poll<T>(
    Future<T?> Function() check, {
    Duration every = const Duration(seconds: 3),
    Duration timeout = const Duration(minutes: 10),
    required String what,
  }) async {
    final end = DateTime.now().add(timeout);
    while (true) {
      final result = await check();
      if (result != null) return result;
      if (DateTime.now().isAfter(end)) throw SocialException('$what is taking too long. Check the app later.');
      await Future<void>.delayed(every);
    }
  }
}
