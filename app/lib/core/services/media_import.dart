import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:reaction_composer/reaction_composer.dart';
import 'package:uuid/uuid.dart';

import '../models/source_item.dart';
import 'app_paths.dart';

/// Brings videos into the library from Photos, Files or a finished download.
class MediaImporter {
  MediaImporter(this.paths, this.composer);

  final AppPaths paths;
  final ReactionComposer composer;
  static const _uuid = Uuid();

  Future<SourceItem?> fromPhotos() async {
    final file = await ImagePicker().pickVideo(source: ImageSource.gallery);
    if (file == null) return null;
    return addFile(file.path, title: _titleFrom(file.name), origin: 'photos', move: true);
  }

  Future<SourceItem?> fromFiles() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(
          label: 'Videos',
          extensions: ['mp4', 'mov', 'm4v'],
          uniformTypeIdentifiers: ['public.movie'],
        ),
      ],
    );
    if (file == null) return null;
    return addFile(file.path, title: _titleFrom(file.name), origin: 'files', move: false);
  }

  /// Copies or moves [path] into the library folder, reads its size and duration and makes
  /// a thumbnail.
  Future<SourceItem> addFile(
    String path, {
    required String title,
    required String origin,
    bool move = false,
    String? url,
    String? platform,
  }) async {
    final id = _uuid.v4();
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
    final info = await composer.probe(dest);
    if (info.width == 0 || info.height == 0) {
      await File(dest).delete();
      throw const FormatException('That file has no video track the iPhone can read.');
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

  static String _titleFrom(String name) {
    final base = p.basenameWithoutExtension(name);
    return base.isEmpty ? 'Video' : base;
  }
}
