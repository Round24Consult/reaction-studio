import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import 'ai_errors.dart';

/// fal.ai with your own key: pictures and short videos from a description, editing a picture
/// with words, expanding it to a new shape and sharper upscaling. Every call goes through fal's
/// queue (submit, wait, fetch) and returns files saved on the iPhone.
class FalClient {
  FalClient(this.http, {this.queue = 'https://queue.fal.run', this.pollEvery = const Duration(milliseconds: 1500)});

  final Dio http;
  final String queue;
  final Duration pollEvery;

  static const imageModel = 'fal-ai/flux/schnell';
  static const editModel = 'fal-ai/flux-pro/kontext';
  static const expandModel = 'fal-ai/bria/expand';
  static const upscaleModel = 'fal-ai/seedvr/upscale/image';
  static const textToVideoModel = 'bytedance/seedance-2.0/text-to-video';
  static const imageToVideoModel = 'bytedance/seedance-2.0/image-to-video';

  /// What a second of AI video costs on fal.ai at 720p (their price list, Dec 2026).
  static const videoDollarsPerSecond = 0.30;

  Options _auth(String key) => Options(headers: {'Authorization': 'Key $key'}, contentType: Headers.jsonContentType);

  /// A picture as a data URI, which fal's models accept for small files.
  static Future<String> dataUri(String path) async {
    final ext = path.toLowerCase();
    final type = ext.endsWith('.png') ? 'image/png' : 'image/jpeg';
    return 'data:$type;base64,${base64Encode(await File(path).readAsBytes())}';
  }

  /// fal's image size preset for a frame shape (width / height).
  static String imageSize(double aspect) {
    if (aspect < 0.8) return 'portrait_16_9';
    if (aspect < 0.95) return 'portrait_4_3';
    if (aspect <= 1.05) return 'square_hd';
    if (aspect < 1.5) return 'landscape_4_3';
    return 'landscape_16_9';
  }

  /// The closest shape a model offers among [allowed] ("9:16", ...) for [aspect].
  static String nearestRatio(double aspect, List<String> allowed) {
    double value(String r) {
      final p = r.split(':');
      return double.parse(p[0]) / double.parse(p[1]);
    }

    return allowed.reduce((a, b) => (value(a) - aspect).abs() <= (value(b) - aspect).abs() ? a : b);
  }

  /// A picture from [prompt], saved to [outPath].
  Future<void> image(String key, {required String prompt, required double aspect, required String outPath}) async {
    final r = await run(key, imageModel, {
      'prompt': prompt,
      'image_size': imageSize(aspect),
      'num_images': 1,
      'output_format': 'png',
    });
    await _download(_firstImage(r), outPath);
  }

  /// [inPath] changed as [prompt] says ("make the sky purple"), saved to [outPath].
  Future<void> edit(String key, {required String inPath, required String prompt, required String outPath}) async {
    final r = await run(key, editModel, {
      'prompt': prompt,
      'image_url': await dataUri(inPath),
      'output_format': 'png',
    });
    await _download(_firstImage(r), outPath);
  }

  /// [inPath] widened or heightened to [ratio] ("9:16"...), the new parts filled in to match.
  Future<void> expand(String key, {required String inPath, required String ratio, required String outPath}) async {
    final r = await run(key, expandModel, {
      'image_url': await dataUri(inPath),
      'aspect_ratio': ratio,
      // Required by the model; ignored when aspect_ratio is given.
      'canvas_size': [1080, 1920],
    });
    await _download(_image(r), outPath);
  }

  /// [inPath] at [factor] times the size, with the detail rebuilt rather than blurred.
  Future<void> upscale(String key, {required String inPath, double factor = 2, required String outPath}) async {
    final r = await run(key, upscaleModel, {
      'image_url': await dataUri(inPath),
      'upscale_mode': 'factor',
      'upscale_factor': factor,
      'output_format': 'png',
    });
    await _download(_image(r), outPath);
  }

  /// A short clip from [prompt] (optionally starting from the picture at [fromImage]), saved to
  /// [outPath] as MP4. [seconds]: 4–15.
  Future<void> video(
    String key, {
    required String prompt,
    required double aspect,
    required int seconds,
    String? fromImage,
    required String outPath,
  }) async {
    final input = <String, dynamic>{
      'prompt': prompt,
      'resolution': '720p',
      'duration': '${seconds.clamp(4, 15)}',
      'aspect_ratio': nearestRatio(aspect, const ['21:9', '16:9', '4:3', '1:1', '3:4', '9:16']),
      'generate_audio': false,
    };
    if (fromImage != null) input['image_url'] = await dataUri(fromImage);
    final r = await run(
      key,
      fromImage == null ? textToVideoModel : imageToVideoModel,
      input,
      timeout: const Duration(minutes: 8),
    );
    final video = r['video'];
    final url = video is Map ? video['url'] as String? : null;
    if (url == null) throw AiException('fal.ai sent back no video. Try again.');
    await _download(url, outPath);
  }

  /// Return vocals first, then the three backing tracks. Only the extracted
  /// source audio leaves the device. Bound the in-memory data URI on mobile.
  Future<List<String>> separateSource(String key, {required String audio, required Directory output}) async {
    final file = File(audio);
    if (await file.length() > 8 * 1024 * 1024) {
      throw AiException('The source audio is over 8 MB. Use a shorter source for separation.');
    }
    const names = ['vocals', 'drums', 'bass', 'other'];
    final result = await run(key, 'fal-ai/demucs', {
      'audio_url': 'data:audio/mp4;base64,${base64Encode(await file.readAsBytes())}',
      'model': 'htdemucs',
      'stems': names,
      'output_format': 'wav',
    }, timeout: const Duration(minutes: 10));
    final files = <String>[];
    for (final name in names) {
      final item = result[name];
      final url = item is Map ? item['url'] : null;
      if (url is! String || Uri.tryParse(url)?.scheme != 'https') {
        throw AiException('fal.ai did not return the full set of separated tracks.');
      }
      final destination = '${output.path}/$name.wav';
      await _download(url, destination);
      files.add(destination);
    }
    return files;
  }

  // MARK: The queue

  /// Submits [input] to [model], waits for it and returns the result.
  Future<Map<String, dynamic>> run(
    String key,
    String model,
    Map<String, dynamic> input, {
    Duration timeout = const Duration(minutes: 3),
  }) => _call(() async {
    final submitted = await http.post<dynamic>('$queue/$model', data: input, options: _auth(key));
    final body = submitted.data is Map ? submitted.data as Map : const {};
    final statusUrl = body['status_url'] as String?;
    final responseUrl = body['response_url'] as String?;
    if (statusUrl == null || responseUrl == null) throw AiException('fal.ai did not take the request. Try again.');
    final end = DateTime.now().add(timeout);
    while (true) {
      final s = await http.get<dynamic>(statusUrl, options: _auth(key));
      final status = s.data is Map ? (s.data as Map)['status'] : null;
      if (status == 'COMPLETED') break;
      if (DateTime.now().isAfter(end)) throw AiException('fal.ai is taking too long. Try again later.');
      await Future<void>.delayed(pollEvery);
    }
    // A failed request is also COMPLETED; its result is the error.
    final result = await http.get<dynamic>(responseUrl, options: _auth(key));
    final data = result.data;
    if (data is! Map<String, dynamic>) throw AiException('fal.ai sent back something unexpected.');
    return data;
  });

  static String _firstImage(Map<String, dynamic> r) {
    final images = r['images'];
    final first = images is List && images.isNotEmpty ? images.first : null;
    final url = first is Map ? first['url'] as String? : null;
    if (url == null) throw AiException('fal.ai sent back no picture. Try again.');
    return url;
  }

  static String _image(Map<String, dynamic> r) {
    final image = r['image'];
    final url = image is Map ? image['url'] as String? : null;
    if (url == null) throw AiException('fal.ai sent back no picture. Try again.');
    return url;
  }

  Future<void> _download(String url, String outPath) => _call(() async {
    final file = File(outPath);
    await file.parent.create(recursive: true);
    if (url.startsWith('data:')) {
      await file.writeAsBytes(base64Decode(url.substring(url.indexOf(',') + 1)), flush: true);
      return;
    }
    await http.download(url, outPath);
  });

  static Future<T> _call<T>(Future<T> Function() body) async {
    try {
      return await body();
    } on DioException catch (e) {
      throw falError(e);
    }
  }
}

/// What went wrong with a fal.ai request, in the app's words.
AiException falError(DioException e) {
  if (e.type == DioExceptionType.connectionError || e.type == DioExceptionType.connectionTimeout) {
    return AiException("Can't reach fal.ai. Check your connection.");
  }
  if (e.type == DioExceptionType.receiveTimeout) return AiException('fal.ai took too long to answer. Try again.');
  final status = e.response?.statusCode;
  final data = e.response?.data;
  final detail = data is Map ? data['detail'] : null;
  String? message;
  if (detail is String) {
    message = detail;
  } else if (detail is List && detail.isNotEmpty && detail.first is Map) {
    message = (detail.first as Map)['msg'] as String?;
  }
  if (status == 401 || status == 403) {
    final lower = (message ?? '').toLowerCase();
    if (lower.contains('balance') || lower.contains('exhausted') || lower.contains('credit')) {
      return AiException('Your fal.ai balance has run out. Top it up on fal.ai, then try again.');
    }
    return AiException("fal.ai didn't accept your API key. Check it in Settings → AI services.", needsKey: true);
  }
  if (status == 429) return AiException('fal.ai is busy for your account right now. Try again in a moment.');
  if (status == 503 || status == 504) return AiException('fal.ai is busy right now. Try again in a moment.');
  if (message != null && message.isNotEmpty) return AiException('fal.ai: $message');
  return AiException('fal.ai: the request failed${status == null ? '' : ' ($status)'}.');
}
