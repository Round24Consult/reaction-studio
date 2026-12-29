import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/features.dart';
import '../../core/models/reaction_project.dart';
import '../../core/models/source_item.dart';
import '../../core/providers.dart';
import '../../core/services/app_paths.dart';
import '../common/format.dart';
import '../common/source_picker_sheet.dart';

class LibraryScreen extends ConsumerWidget {
  const LibraryScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final library = ref.watch(libraryProvider);
    final paths = ref.watch(appPathsProvider);
    final flags = ref.watch(featureFlagsProvider);
    final canDownload = flags.on(AppFeature.sourceDownload);
    final tutorial = flags.on(AppFeature.sourceScreen);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Reaction Studio'),
        actions: [
          IconButton(tooltip: 'Publishing history', icon: const Icon(Icons.history), onPressed: () => context.push('/publishing-history')),
          IconButton(
            icon: const Icon(Icons.settings_outlined),
            tooltip: 'Settings',
            onPressed: () => context.push('/settings'),
          ),
        ],
      ),
      body: library.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Could not open your library: $e')),
        data: (data) => CustomScrollView(
          slivers: [
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              sliver: SliverToBoxAdapter(
                child: Row(
                  children: [
                    Expanded(
                      child: _BigAction(
                        icon: Icons.fiber_manual_record,
                        iconColor: const Color(0xFFFF3B30),
                        label: 'New reaction',
                        onTap: () => showSourcePicker(context, ref),
                      ),
                    ),
                    if (canDownload) ...[
                      const SizedBox(width: 12),
                      Expanded(
                        child: _BigAction(
                          icon: Icons.download,
                          label: 'Download video',
                          onTap: () => context.push('/download'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              sliver: SliverToBoxAdapter(
                child: Row(
                  children: [
                    if (flags.on(AppFeature.sourcePhotos) || flags.on(AppFeature.sourceFiles) ||
                        data.sources.any((s) => !s.isImage))
                      Expanded(
                        child: _BigAction(
                          icon: Icons.video_file_outlined,
                          label: 'Edit video',
                          onTap: () => context.push('/edit-video'),
                        ),
                      ),
                    if (tutorial) ...[
                      const SizedBox(width: 12),
                      Expanded(
                        child: _BigAction(
                          icon: Icons.screen_share_outlined,
                          label: 'Phone tutorial',
                          onTap: () => context.push('/tutorial'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (Platform.isMacOS && flags.on(AppFeature.queueEnabled))
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                sliver: SliverToBoxAdapter(
                  child: FilledButton.tonalIcon(
                    icon: const Icon(Icons.schedule_send_outlined),
                    label: const Padding(
                      padding: EdgeInsets.all(14),
                      child: Text('Publishing queue'),
                    ),
                    onPressed: () => context.push('/publishing-queue'),
                  ),
                ),
              ),
            _header('Your projects', data.projects.isEmpty ? null : '${data.projects.length}'),
            if (data.projects.isEmpty)
              const _Empty(text: 'Your recordings and video edits will appear here.')
            else
              SliverList.builder(
                itemCount: data.projects.length,
                itemBuilder: (context, i) => _ProjectTile(project: data.projects[i], paths: paths),
              ),
            _header('To react to', data.sources.isEmpty ? null : '${data.sources.length}'),
            if (data.sources.isEmpty)
              _Empty(text: canDownload ? 'Download a video, or import a video or photo.' : 'Import a video or photo.')
            else
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                sliver: SliverGrid.builder(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 220,
                    mainAxisSpacing: 12,
                    crossAxisSpacing: 12,
                    childAspectRatio: 0.95,
                  ),
                  itemCount: data.sources.length,
                  itemBuilder: (context, i) => _SourceTile(source: data.sources[i], paths: paths),
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 40)),
          ],
        ),
      ),
    );
  }

  Widget _header(String title, String? count) => SliverPadding(
    padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
    sliver: SliverToBoxAdapter(
      child: Row(
        children: [
          Text(title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          if (count != null) ...[
            const SizedBox(width: 8),
            Text(count, style: const TextStyle(color: Colors.white54)),
          ],
        ],
      ),
    ),
  );
}

class _BigAction extends StatelessWidget {
  const _BigAction({required this.icon, required this.label, required this.onTap, this.iconColor});

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white.withValues(alpha: 0.07),
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 22),
          child: Column(
            children: [
              Icon(icon, size: 34, color: iconColor),
              const SizedBox(height: 8),
              Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
            ],
          ),
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => SliverToBoxAdapter(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
      child: Text(text, style: const TextStyle(color: Colors.white54)),
    ),
  );
}

class _Thumb extends StatelessWidget {
  const _Thumb({required this.path, this.icon = Icons.movie_outlined});

  final String? path;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final p = path;
    return ColoredBox(
      color: Colors.white10,
      child: p == null
          ? Icon(icon, color: Colors.white38)
          : Image.file(
              File(p),
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Icon(icon, color: Colors.white38),
            ),
    );
  }
}

class _ProjectTile extends ConsumerWidget {
  const _ProjectTile({required this.project, required this.paths});

  final ReactionProject project;
  final AppPaths paths;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final exports = project.exports.length;
    final thumbnail = project.edit.cover?.previewFile ?? project.thumbFile;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: SizedBox(
        width: 48,
        height: 64,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: _Thumb(
            path: thumbnail == null ? null : paths.abs(thumbnail),
            icon: project.standalone ? Icons.movie_outlined : Icons.face_outlined,
          ),
        ),
      ),
      title: Text(project.sourceTitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        "${project.standalone ? 'Video  ·  ' : ''}"
        '${formatDuration(project.cameraDuration)}  ·  ${formatDate(project.createdAt)}'
        '${exports > 0 ? '  ·  $exports export${exports == 1 ? '' : 's'}' : ''}',
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => context.push('/export/${project.id}'),
      onLongPress: () async {
        final ok = await _confirm(
          context,
          project.standalone ? 'Delete this video project?' : 'Delete this reaction?',
          'The take and its exports are removed from the app. Videos already saved to Photos stay there.',
        );
        if (ok) await ref.read(libraryProvider.notifier).removeProject(project.id);
      },
    );
  }
}

class _SourceTile extends ConsumerWidget {
  const _SourceTile({required this.source, required this.paths});

  final SourceItem source;
  final AppPaths paths;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => context.push('/studio/${source.id}'),
      onLongPress: () async {
        final ok = await _confirm(
          context,
          'Delete this ${source.kindName}?',
          source.title,
        );
        if (!ok) return;
        final removed = await ref.read(libraryProvider.notifier).removeSource(source.id);
        if (!removed && context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                'A reaction still uses this ${source.kindName}. '
                'Delete the reaction first.',
              ),
            ),
          );
        }
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(12),
                  child: _Thumb(path: source.thumbFile == null ? null : paths.abs(source.thumbFile!)),
                ),
                Positioned(
                  right: 6,
                  bottom: 6,
                  child: _Badge(
                    source.isLyrics
                        ? 'Lyrics · ${formatDuration(source.duration)}'
                        : source.isTextStatus
                        ? 'Text'
                        : source.isImage
                        ? 'Photo'
                        : source.isScreenRecording
                        ? 'Screen · ${formatDuration(source.duration)}'
                        : formatDuration(source.duration),
                  ),
                ),
                if (source.platform != null)
                  Positioned(left: 6, top: 6, child: _Badge(source.platform!)),
              ],
            ),
          ),
          const SizedBox(height: 6),
          Text(source.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 13)),
        ],
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(6)),
    child: Text(text, style: const TextStyle(fontSize: 11)),
  );
}

Future<bool> _confirm(BuildContext context, String title, String body) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Delete')),
      ],
    ),
  );
  return ok ?? false;
}
