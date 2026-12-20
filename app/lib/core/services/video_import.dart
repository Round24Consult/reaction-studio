import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:reaction_composer/reaction_composer.dart';
import 'package:uuid/uuid.dart';

import '../models/export_preset.dart';
import '../models/reaction_project.dart';
import '../models/source_item.dart';
import 'app_paths.dart';

/// Own a copy before opening an editor. A picker URL can expire and a library
/// source can be deleted independently. Only the new directory is rolled back.
class VideoImport {
  VideoImport(this.paths, this.composer);
  final AppPaths paths;
  final ReactionComposer composer;

  Future<String> save(
    String input, {
    required String title,
    required Future<void> Function(ReactionProject) saveProject,
    Future<void> Function(SourceItem)? saveForFaceCamera,
  }) async {
    final id = const Uuid().v4();
    final face = saveForFaceCamera != null;
    final folder = Directory(
      face ? p.join(paths.sourcesDir, id) : paths.projectDir(id),
    );
    final ext = p.extension(input).toLowerCase();
    final file = p.join(folder.path, 'clip${ext.isEmpty ? ".mp4" : ext}');
    const invalid = FormatException(
      'Choose a playable video with a nonzero duration. Try exporting as MP4 or MOV.',
    );
    try {
      await folder.create(recursive: true);
      await File(input).copy(file);
      final MediaInfo info;
      try {
        info = await composer.probe(file);
      } catch (_) {
        throw invalid;
      }
      if (!info.durationSec.isFinite ||
          info.durationSec <= 0 ||
          info.width <= 0 ||
          info.height <= 0) {
        throw invalid;
      }
      final fps = info.fps.isFinite && info.fps > 0 ? info.fps : 30.0;
      final thumb = p.join(folder.path, 'poster.jpg');
      String? poster;
      try {
        await composer.thumbnail(file, info.durationSec > 2 ? 1 : 0, thumb);
        poster = paths.rel(thumb);
      } catch (_) {
        // A thumbnail failure shouldn't cost someone their recording.
      }
      final name = title.trim().isEmpty ? 'Imported video' : title.trim();
      final relative = paths.rel(file);
      if (face) {
        await saveForFaceCamera(
          SourceItem(
            id: id,
            title: name,
            file: relative,
            thumbFile: poster,
            duration: info.durationSec,
            width: info.width,
            height: info.height,
            fps: fps,
            origin: 'phoneScreen',
            createdAt: DateTime.now(),
          ),
        );
      } else {
        await saveProject(
          ReactionProject(
            id: id,
            createdAt: DateTime.now(),
            sourceId: id,
            sourceFile: relative,
            sourceTitle: name,
            sourceDuration: info.durationSec,
            sourceWidth: info.width,
            sourceHeight: info.height,
            sourceFps: fps,
            cameraFile: relative,
            cameraDuration: info.durationSec,
            events: const [],
            aspect: AspectPreset.closest(info.width / info.height),
            layouts: const {},
            thumbFile: poster,
            standalone: true,
            sourceVolume: 0,
          ),
        );
      }
      return id;
    } catch (_) {
      try {
        if (await folder.exists()) await folder.delete(recursive: true);
      } on FileSystemException {
        // Preserve the import error.
      }
      rethrow;
    }
  }
}
