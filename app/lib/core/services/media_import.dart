import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:reaction_composer/reaction_composer.dart';
import 'package:uuid/uuid.dart';

import '../models/source_item.dart';
import 'app_paths.dart';

/// Brings videos and photos into the library from Photos, Files or a finished download.
class MediaImporter {
  MediaImporter(this.paths, this.composer);

  final AppPaths paths;
  final ReactionComposer composer;
  static const _uuid = Uuid();

  /// A video or a photo from the photo library.
  Future<SourceItem?> fromPhotos() async {
    final file = await ImagePicker().pickMedia();
    if (file == null) return null;
    return addFile(file.path, title: _titleFrom(file.name), origin: 'photos', move: true);
  }

  Future<SourceItem?> fromFiles() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: 'Videos and photos',
          extensions: ['mp4', 'mov', 'm4v', ...imageExtensions],
          uniformTypeIdentifiers: ['public.movie', 'public.image'],
        ),
      ],
    );
    if (file == null) return null;
    return addFile(file.path, title: _titleFrom(file.name), origin: 'files', move: false);
  }

  static const imageExtensions = [
    'jpg',
    'jpeg',
    'png',
    'heic',
    'heif',
    'webp',
    'gif',
    'bmp',
    'tif',
    'tiff',
  ];

  static bool isImagePath(String path) =>
      imageExtensions.contains(p.extension(path).toLowerCase().replaceFirst('.', ''));

  /// Copies or moves [path] into the library folder, reads its size and duration and makes
  /// a thumbnail. Photos are stored as upright JPEGs.
  Future<SourceItem> addFile(
    String path, {
    required String title,
    required String origin,
    bool move = false,
    String? url,
    String? platform,
  }) async {
    final id = _uuid.v4();
    if (isImagePath(path)) {
      return _addImage(
        id,
        path,
        title: title,
        origin: origin,
        move: move,
        url: url,
        platform: platform,
      );
    }
    final ext = p.extension(path).isEmpty ? '.mp4' : p.extension(path).toLowerCase();
    final dest = p.join(paths.sourcesDir, '$id$ext');
    if (move) {
      try {
        await File(path).rename(dest);
      } on FileSystemException {
        await File(path).copy(dest);
        await File(path).delete();
      }
    } else {
      await File(path).copy(dest);
    }
    MediaInfo? info;
    try {
      info = await composer.probe(dest);
    } catch (_) {
      info = null;
    }
    if (info == null || info.width == 0 || info.height == 0) {
      // Not a video: it may still be a photo with an unusual name.
      try {
        return await _addImage(
          id,
          dest,
          title: title,
          origin: origin,
          move: true,
          url: url,
          platform: platform,
        );
      } catch (_) {
        await File(dest).delete().catchError((_) => File(dest));
        throw const FormatException(
          'That file is not a video or photo the iPhone can read.',
        );
      }
    }
    String? thumb;
    try {
      final thumbPath = p.join(paths.sourcesDir, '$id.jpg');
      await composer.thumbnail(dest, info.durationSec > 2 ? 1.0 : 0.0, thumbPath);
      thumb = paths.rel(thumbPath);
    } catch (_) {
      thumb = null;
    }
    return SourceItem(
      id: id,
      title: title,
      file: paths.rel(dest),
      thumbFile: thumb,
      duration: info.durationSec,
      width: info.width,
      height: info.height,
      fps: info.fps,
      origin: origin,
      url: url,
      platform: platform,
      createdAt: DateTime.now(),
    );
  }

  Future<SourceItem> _addImage(
    String id,
    String path, {
    required String title,
    required String origin,
    required bool move,
    String? url,
    String? platform,
  }) async {
    final dest = p.join(paths.sourcesDir, '$id.jpg');
    final info = await composer.importImage(path, dest);
    if (move) {
      try {
        await File(path).delete();
      } on FileSystemException {
        // The picker's temporary copy is already gone.
      }
    }
    return SourceItem(
      id: id,
      title: title,
      file: paths.rel(dest),
      thumbFile: paths.rel(dest),
      duration: 0,
      width: info.width,
      height: info.height,
      fps: 0,
      origin: origin,
      url: url,
      platform: platform,
      createdAt: DateTime.now(),
      kind: 'image',
    );
  }

  static String _titleFrom(String name) {
    final base = p.basenameWithoutExtension(name);
    return base.isEmpty ? 'Video' : base;
  }
}
