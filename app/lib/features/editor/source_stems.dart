import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as path;
import 'package:reaction_composer/reaction_composer.dart';

import '../../core/ai/ai_errors.dart';
import '../../core/ai/ai_providers.dart';
import '../../core/ai/ai_services.dart';
import '../../core/models/audio_items.dart';
import '../../core/models/reaction_project.dart';
import '../../core/providers.dart';
import '../common/format.dart';
import 'sound_tools.dart';

/// Import two local stems or run Demucs with the creator's own account. Both
/// paths produce a new folder so Undo can always restore the previous version.
Future<SourceStems?> prepareStems(
  BuildContext context,
  WidgetRef ref,
  ReactionProject project, {
  required bool local,
}) async {
  final paths = ref.read(appPathsProvider);
  final composer = ref.read(composerProvider);
  final fal = ref.read(falProvider);
  final source = paths.abs(project.sourceFile);
  late final Future<List<String>> Function(Directory) prepare;

  if (local) {
    final picked = await openFiles(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Vocals and backing', uniformTypeIdentifiers: ['public.audio']),
      ],
    );
    if (!context.mounted || picked.isEmpty) return null;
    if (picked.length != 2) throw AiException('Select both files together, one vocal and one backing track.');
    final index = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Which file has the vocals?'),
        children: [
          for (var i = 0; i < 2; i++)
            SimpleDialogOption(onPressed: () => Navigator.pop(ctx, i), child: Text(picked[i].name)),
          SimpleDialogOption(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
        ],
      ),
    );
    if (!context.mounted || index == null) return null;
    prepare = (folder) async {
      final files = <String>[];
      for (final file in [picked[index], picked[1 - index]]) {
        final out = path.join(folder.path, 'track${files.length}${path.extension(file.name)}');
        await file.saveTo(out);
        files.add(out);
      }
      return files;
    };
  } else {
    final key = await keyFor(context, ref, AiService.fal, 'Separate vocals');
    if (!context.mounted || key == null) return null;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Separate vocals and backing?'),
        scrollable: true,
        content: Text(
          'Send the entire source audio (${formatDuration(project.sourceDuration)}) to fal.ai for Demucs separation. '
          'This charges your fal.ai account. Your camera and mic stay here. The tracks can take considerable space. '
          'Removing backing does not clear song rights.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Separate')),
        ],
      ),
    );
    if (!context.mounted || go != true) return null;
    prepare = (folder) async {
      final raw = File(path.join(folder.path, 'source.m4a'));
      await composer.extractAudio(source, raw.path);
      final files = await fal.separateSource(key, audio: raw.path, output: folder);
      await raw.delete();
      return files;
    };
  }

  if (!context.mounted) return null;
  return withBusy(context, local ? 'Importing tracks…' : 'Separating the source audio…', () async {
    final folder = await Directory(paths.projectDir(project.id)).createTemp('stems-');
    try {
      final files = await prepare(folder);
      return await validateStems(files, composer, project.sourceDuration, paths.rel);
    } catch (_) {
      await folder.delete(recursive: true).catchError((_) => folder);
      rethrow;
    }
  });
}

Future<SourceStems> validateStems(
  List<String> files,
  ReactionComposer composer,
  double duration,
  String Function(String) relative,
) async {
  for (final file in files) {
    final seconds = await composer.audioDuration(file);
    if (!seconds.isFinite || seconds <= 0 || (seconds - duration).abs() > 0.25) {
      throw PlatformException(code: 'length', message: 'Use full-length tracks that start with the source video.');
    }
  }
  return SourceStems(files.map(relative).toList());
}
