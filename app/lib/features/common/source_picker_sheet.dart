import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/features.dart';
import '../../core/models/source_item.dart';
import '../../core/providers.dart';
import '../studio/floating_prompter.dart';
import '../studio/teleprompter_settings.dart';
import 'format.dart';

/// Asks where the video, photo or typed status to react to comes from, then opens the studio.
/// Only the ways switched on in the admin dashboard are offered.
Future<void> showSourcePicker(BuildContext context, WidgetRef ref) async {
  unawaited(ref.read(featureFlagsProvider.notifier).refresh());
  final choice = await showModalBottomSheet<Object>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => const _SourcePickerSheet(),
  );
  if (!context.mounted || choice == null) return;
  if (choice is SourceItem) {
    context.push('/studio/${choice.id}');
    return;
  }
  if (choice == 'download') {
    context.push('/download');
    return;
  }
  if (choice == kCameraSourceId) {
    context.push('/studio/$kCameraSourceId');
    return;
  }
  if (choice == 'floating') {
    final prefs = ref.read(prefsProvider);
    final settings = await editTeleprompter(context, TeleprompterSettings.read(prefs), floating: true);
    if (settings == null) return;
    await settings.write(prefs);
    if (context.mounted) await showFloatingPrompter(context, settings);
    return;
  }
  if (choice == 'screen') {
    context.push('/studio/$kLiveScreenSourceId');
    return;
  }
  if (choice == 'text') {
    final item = await context.push<SourceItem>('/status');
    if (item == null || !context.mounted) return;
    await ref.read(libraryProvider.notifier).addSource(item);
    if (context.mounted) context.push('/studio/${item.id}');
    return;
  }
  final importer = ref.read(importerProvider);
  final messenger = ScaffoldMessenger.of(context);
  try {
    final item = choice == 'photos' ? await importer.fromPhotos() : await importer.fromFiles();
    if (item == null) return;
    await ref.read(libraryProvider.notifier).addSource(item);
    if (context.mounted) context.push('/studio/${item.id}');
  } on FormatException catch (e) {
    messenger.showSnackBar(SnackBar(content: Text(e.message)));
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('Could not import that file: $e')));
  }
}

class _SourcePickerSheet extends ConsumerWidget {
  const _SourcePickerSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final library = ref.watch(libraryProvider).value;
    final paths = ref.watch(appPathsProvider);
    final features = ref.watch(featureFlagsProvider);
    final sources = library?.sources ?? const <SourceItem>[];
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text('What are you reacting to?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
            ),
            if (!Platform.isMacOS && features.on(AppFeature.teleprompter))
              ListTile(
                leading: const Icon(Icons.account_circle_outlined),
                title: const Text('Camera only'),
                subtitle: const Text('Record yourself with an optional teleprompter'),
                onTap: () => Navigator.pop(context, kCameraSourceId),
              ),
            if (Platform.isIOS && features.on(AppFeature.teleprompter))
              ListTile(
                leading: const Icon(Icons.picture_in_picture_alt),
                title: const Text('Floating script'),
                subtitle: const Text('Read over iPhone Camera or another app'),
                onTap: () => Navigator.pop(context, 'floating'),
              ),
            if (features.on(AppFeature.sourceDownload))
              ListTile(
                leading: const Icon(Icons.link),
                title: const Text('Download from a link'),
                subtitle: const Text('YouTube, TikTok, Instagram, Facebook, X'),
                onTap: () => Navigator.pop(context, 'download'),
              ),
            if (features.on(AppFeature.sourceText))
              ListTile(
                leading: const Icon(Icons.text_fields),
                title: const Text('Write something'),
                subtitle: const Text('Type a status or scroll lyrics'),
                onTap: () => Navigator.pop(context, 'text'),
              ),
            if (features.on(AppFeature.sourcePhotos))
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('Import from Photos'),
                subtitle: const Text('A video or a photo'),
                onTap: () => Navigator.pop(context, 'photos'),
              ),
            if (features.on(AppFeature.sourceFiles))
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: const Text('Import from Files'),
                subtitle: const Text('A video or a photo'),
                onTap: () => Navigator.pop(context, 'files'),
              ),
            if (features.on(AppFeature.sourceScreen))
              ListTile(
                leading: const Icon(Icons.desktop_mac_outlined),
                title: const Text('Mirror your computer screen'),
                subtitle: const Text('Your Mac screen on top, you below: for tutorials'),
                onTap: () => Navigator.pop(context, 'screen'),
              ),
            if (sources.isNotEmpty) ...[
              const Divider(),
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 4, 16, 4),
                child: Text('From your library', style: TextStyle(color: Colors.white60)),
              ),
              for (final s in sources)
                ListTile(
                  leading: SizedBox(
                    width: 64,
                    height: 40,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(6),
                      child: s.thumbFile == null
                          ? const ColoredBox(color: Colors.white10, child: Icon(Icons.movie_outlined))
                          : Image.file(File(paths.abs(s.thumbFile!)), fit: BoxFit.cover),
                    ),
                  ),
                  title: Text(s.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                  subtitle: Text(
                    [
                      if (s.platform != null) s.platform!,
                      if (s.isLyrics) 'Lyrics',
                      if (s.isScreenRecording) 'Screen',
                      s.isTextStatus
                          ? 'Text'
                          : s.isImage
                          ? 'Photo'
                          : formatDuration(s.duration),
                    ].join('  ·  '),
                  ),
                  onTap: () => Navigator.pop(context, s),
                ),
            ],
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }
}
