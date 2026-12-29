import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/services.dart';

import '../models/reaction_project.dart';
import 'social_models.dart';

// A cover is optional. Never follow links or substitute a path from metadata.
Future<Uint8List?> _jpeg(String path) async {
  const limit = 2000000;
  if (await FileSystemEntity.type(path, followLinks: false) !=
      FileSystemEntityType.file) {
    return null;
  }
  final file = File(path);
  if (await file.length() > limit) return null;
  final bytes = await file.readAsBytes();
  if (bytes.length < 4 ||
      bytes.length > limit ||
      bytes[0] != 0xff ||
      bytes[1] != 0xd8 ||
      bytes[2] != 0xff ||
      bytes[bytes.length - 2] != 0xff ||
      bytes.last != 0xd9) {
    return null;
  }
  return bytes;
}

/// Snapshot of one numbered package. Re-read the package immediately before use.
class ReadyVideo {
  const ReadyVideo({
    required this.number,
    required this.sourceId,
    required this.sha256,
    required this.path,
    required this.title,
    required this.description,
    required this.url,
    required this.published,
    required this.links,
    this.platformCopy = const {},
    this.captionsSha256 = '',
    this.coverSha256,
    this.coverInvalid = false,
  });

  final String number, sourceId, sha256, captionsSha256, path;
  final String title, description, url;
  final bool published;
  final Map<SocialPlatform, String> links;

  /// Complete, editable text for each destination. Older packages share one description.
  final Map<SocialPlatform, String> platformCopy;
  final String? coverSha256;
  final bool coverInvalid;
  String? get coverPath =>
      coverSha256 == null ? null : ExportRecord.coverPathFor(path);

  /// Bind the preview and upload to the same bytes, even after a folder refresh.
  Future<Uint8List?> readCover({String? videoPath}) async {
    if (coverSha256 == null) return null;
    try {
      final bytes = await _jpeg(ExportRecord.coverPathFor(videoPath ?? path));
      if (bytes != null &&
          crypto.sha256.convert(bytes).toString() == coverSha256) {
        return bytes;
      }
    } on FileSystemException {
      // Removed or no longer readable.
    }
    return null;
  }

  factory ReadyVideo.fromJson(Map<String, dynamic> json) => ReadyVideo(
    number: json['number'] as String,
    sourceId: json['sourceId'] as String,
    sha256: json['sha256'] as String,
    captionsSha256: json['captionsSha256'] as String? ?? '',
    coverSha256: json['coverSha256'] as String?,
    coverInvalid: json['coverInvalid'] as bool? ?? false,
    path: json['path'] as String,
    title: json['title'] as String,
    description: json['description'] as String,
    platformCopy: Map.unmodifiable({
      for (final e in (json['platformCopy'] as Map? ?? const {}).entries)
        SocialPlatform.values.byName(e.key as String): e.value as String,
    }),
    url: json['url'] as String,
    published: json['published'] as bool,
    links: Map.unmodifiable({
      for (final e in (json['links'] as Map).entries)
        SocialPlatform.values.byName(e.key as String): e.value as String,
    }),
  );

  Map<String, dynamic> toJson() => {
    'number': number,
    'sourceId': sourceId,
    'sha256': sha256,
    'captionsSha256': captionsSha256,
    if (coverSha256 != null) 'coverSha256': coverSha256,
    if (coverInvalid) 'coverInvalid': true,
    'path': path,
    'title': title,
    'description': description,
    if (platformCopy.isNotEmpty)
      'platformCopy': {
        for (final e in platformCopy.entries) e.key.name: e.value,
      },
    'url': url,
    'published': published,
    'links': {for (final e in links.entries) e.key.name: e.value},
  };
}

/// The bundled helper uses the same directory lock and CSV dialect as the
/// Ejeh Daily delivery tools. No lock is held while uploading to a platform.
class QueueCatalog {
  const QueueCatalog(this.readyPath);

  final String readyPath;

  // Inspect only the local sidecar. A broken JPEG must not hide other videos.
  Future<ReadyVideo> _snapshot(Map<String, dynamic> row) async {
    final path = ExportRecord.coverPathFor(row['path'] as String);
    try {
      if (await FileSystemEntity.type(path, followLinks: false) ==
          FileSystemEntityType.notFound) {
        return ReadyVideo.fromJson(row);
      }
      final bytes = await _jpeg(path);
      if (bytes != null) {
        final codec = await ui.instantiateImageCodec(
          bytes,
          targetWidth: 96,
          allowUpscaling: false,
        );
        try {
          (await codec.getNextFrame()).image.dispose();
          return ReadyVideo.fromJson({
            ...row,
            'coverSha256': crypto.sha256.convert(bytes).toString(),
          });
        } finally {
          codec.dispose();
        }
      }
    } on Exception {
      // Missing permissions or undecodable image. Preview a video frame instead.
    }
    return ReadyVideo.fromJson({...row, 'coverInvalid': true});
  }

  Future<List<ReadyVideo>> scan() async {
    final rows = await _run('scan') as List;
    return [
      for (final row in rows) await _snapshot(row as Map<String, dynamic>),
    ];
  }

  Future<ReadyVideo> verify(ReadyVideo video) async {
    final row = await _run('verify', {'video': video.toJson()});
    return _snapshot(row as Map<String, dynamic>);
  }

  /// [complete] refers to the selected destinations, even when a platform
  /// confirmed publication without returning a public URL.
  Future<void> record(
    ReadyVideo video,
    Map<SocialPlatform, String> links, {
    required bool complete,
    required bool archive,
  }) async {
    await _run('record', {
      'video': video.toJson(),
      'links': {for (final e in links.entries) e.key.name: e.value},
      'complete': complete,
      'archive': archive,
    });
  }

  Future<void> cacheMetrics(List<Map<String, Object?>> posts) async {
    if (posts.isNotEmpty) await _run('metrics', {'posts': posts});
  }

  Future<Object?> _run(
    String action, [
    Map<String, dynamic> args = const {},
  ]) async {
    final script = await rootBundle.loadString('assets/queue_catalog.py');
    for (final python in [
      '/opt/homebrew/bin/python3',
      '/usr/local/bin/python3',
      '/usr/bin/python3',
    ]) {
      if (!await File(python).exists()) continue;
      // Only bundled code is executable. Paths, captions and links travel as data.
      final process = await Process.start(python, [
        '-I',
        '-B',
        '-X',
        'utf8',
        '-c',
        script,
      ]);
      final output = process.stdout.transform(utf8.decoder).join();
      final error = process.stderr.transform(utf8.decoder).join();
      process.stdin.add(
        utf8.encode(
          jsonEncode({'readyPath': readyPath, 'action': action, ...args}),
        ),
      );
      await process.stdin.close();
      if (await process.exitCode != 0) {
        throw SocialException((await error).trim());
      }
      return jsonDecode(await output);
    }
    throw SocialException(
      'Install Python 3 on this Mac to open the posting queue.',
    );
  }
}
