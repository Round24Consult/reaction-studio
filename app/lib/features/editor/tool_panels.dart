import 'package:flutter/material.dart';

import '../../core/models/audio_items.dart';
import '../../core/models/layout_spec.dart';
import '../../core/models/overlays.dart';
import '../../core/models/reaction_project.dart';
import '../../core/models/take_edit.dart';
import '../../core/source_timing.dart';
import '../common/format.dart';
import '../common/layout_picker.dart';

/// A tool button in the bottom bar.
class ToolItem {
  const ToolItem(this.icon, this.label, this.onTap);

  final IconData icon;
  final String label;
  final VoidCallback onTap;
}

/// The bottom bar of tools.
class ToolBar extends StatelessWidget {
  const ToolBar({super.key, required this.items});

  final List<ToolItem> items;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 72,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        children: [
          for (final item in items)
            InkWell(
              onTap: item.onTap,
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                width: 76,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(item.icon, size: 24),
                    const SizedBox(height: 6),
                    Text(item.label, style: const TextStyle(fontSize: 12)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A tool's controls, with its name and a done button.
class ToolPanel extends StatelessWidget {
  const ToolPanel({super.key, required this.title, required this.onDone, required this.child});

  final String title;
  final VoidCallback onDone;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 230),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 4, 0),
            child: Row(
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                const Spacer(),
                IconButton(tooltip: 'Done', icon: const Icon(Icons.check), onPressed: onDone),
              ],
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: child,
            ),
          ),
        ],
      ),
    );
  }
}

class LayoutPanel extends StatelessWidget {
  const LayoutPanel({
    super.key,
    required this.spec,
    required this.onChanged,
    this.standalone = false,
    required this.cutout,
    required this.onCutout,
  });

  final LayoutSpec spec;
  final void Function(LayoutSpec spec, {String? group}) onChanged;
  final bool standalone;
  final bool cutout;
  final ValueChanged<bool> onCutout;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!standalone) LayoutPicker(value: spec.type, onChanged: (t) => onChanged(spec.copyWith(type: t))),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            if (spec.type != LayoutType.cameraOnly)
              FilterChip(
                label: const Text('Fill video'),
                selected: spec.sourceFill,
                onSelected: (v) => onChanged(spec.copyWith(sourceFill: v)),
              ),
            FilterChip(
              label: Text(standalone ? 'Fill video' : 'Fill camera'),
              selected: spec.cameraFill,
              onSelected: (v) => onChanged(spec.copyWith(cameraFill: v)),
            ),
            FilterChip(
              label: Text(standalone ? 'Mirror video' : 'Mirror camera'),
              selected: spec.mirrorCamera,
              onSelected: (v) => onChanged(spec.copyWith(mirrorCamera: v)),
            ),
            if (spec.type != LayoutType.cameraOnly)
              ActionChip(
                avatar: const Icon(Icons.swap_vert, size: 18),
                label: const Text('Swap'),
                onPressed: () => onChanged(spec.copyWith(swap: !spec.swap)),
              ),
          ],
        ),
        SpacingSlider(
          value: spec.spacing,
          onChanged: (v) => onChanged(spec.copyWith(spacing: v), group: 'spacing'),
        ),
        if (!standalone) SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: const Text('Cut out my background'),
          subtitle: const Text(
            'Only you stay in the camera window. In the bubble layout you appear right over the video.',
            style: TextStyle(fontSize: 12),
          ),
          value: cutout,
          onChanged: onCutout,
        ),
        if (!standalone) const Text(
          'Drag the divider or the bubble in the preview to resize the windows.',
          style: TextStyle(fontSize: 12, color: Colors.white54),
        ),
      ],
    );
  }
}

class SpacingSlider extends StatelessWidget {
  const SpacingSlider({super.key, required this.value, required this.onChanged});

  final double value;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) => SliderRow(
    icon: Icons.border_outer,
    label: 'Spacing',
    value: value,
    max: LayoutSpec.kMaxSpacing,
    display: value <= 0 ? 'None' : '${(value / LayoutSpec.kMaxSpacing * 100).round()}%',
    onChanged: onChanged,
  );
}

class ZoomPanel extends StatelessWidget {
  const ZoomPanel({
    super.key,
    required this.target,
    required this.sourceShown,
    required this.track,
    required this.atKey,
    required this.onTarget,
    required this.onToggleKey,
    required this.onReset,
    required this.onPrevKey,
    required this.onNextKey,
  });

  final PaneKind target;
  final bool sourceShown;
  final ZoomTrack track;
  final bool atKey;
  final ValueChanged<PaneKind> onTarget;
  final VoidCallback onToggleKey;
  final VoidCallback? onReset;
  final VoidCallback onPrevKey;
  final VoidCallback onNextKey;

  @override
  Widget build(BuildContext context) {
    final String status;
    if (track.animated) {
      status = '${track.keys.length} keyframes: the zoom moves between them.';
    } else if (track.isEmpty || track.keys.first.value.isNone) {
      status = 'Pinch and drag the picture in the preview to zoom in.';
    } else {
      status = 'The same zoom for the whole video. Add keyframes at two moments to animate it.';
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sourceShown) SegmentedButton<PaneKind>(
          segments: [
            ButtonSegment(
              value: PaneKind.source,
              label: const Text('Video'),
              icon: const Icon(Icons.movie_outlined),
              enabled: sourceShown,
            ),
            const ButtonSegment(
              value: PaneKind.camera,
              label: Text('Camera'),
              icon: Icon(Icons.person_outline),
            ),
          ],
          selected: {target},
          onSelectionChanged: (s) => onTarget(s.first),
        ),
        const SizedBox(height: 8),
        Text(status, style: const TextStyle(fontSize: 12, color: Colors.white70)),
        const SizedBox(height: 6),
        Row(
          children: [
            IconButton(
              tooltip: 'Previous keyframe',
              icon: const Icon(Icons.chevron_left),
              onPressed: track.keys.length > 1 ? onPrevKey : null,
            ),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: onToggleKey,
                icon: Icon(atKey ? Icons.remove_circle_outline : Icons.add_circle_outline, size: 18),
                label: Text(atKey ? 'Remove keyframe' : 'Add keyframe'),
              ),
            ),
            IconButton(
              tooltip: 'Next keyframe',
              icon: const Icon(Icons.chevron_right),
              onPressed: track.keys.length > 1 ? onNextKey : null,
            ),
            TextButton(onPressed: onReset, child: const Text('Reset')),
          ],
        ),
      ],
    );
  }
}

class BackgroundPanel extends StatelessWidget {
  const BackgroundPanel({
    super.key,
    required this.background,
    required this.spacing,
    required this.onBackground,
    required this.onSpacing,
  });

  final BackgroundStyle background;
  final double spacing;
  final ValueChanged<BackgroundStyle> onBackground;
  final ValueChanged<double> onSpacing;

  static const swatches = <int>[
    0xFF000000,
    0xFFFFFFFF,
    0xFF1C1C22,
    0xFFF2E8DC,
    0xFFFF3B30,
    0xFFFF9500,
    0xFFFFCC00,
    0xFF34C759,
    0xFF00C7BE,
    0xFF0A84FF,
    0xFF5E5CE6,
    0xFFFF2D55,
  ];

  @override
  Widget build(BuildContext context) {
    final blur = background.kind == BackgroundKind.blur;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 52,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              _Swatch(
                selected: blur,
                label: 'Blur',
                onTap: () => onBackground(const BackgroundStyle()),
                child: const Icon(Icons.blur_on, size: 22),
              ),
              for (final c in swatches)
                _Swatch(
                  selected: !blur && background.color == c,
                  label: 'Colour',
                  color: Color(c),
                  onTap: () => onBackground(BackgroundStyle(kind: BackgroundKind.color, color: c)),
                ),
            ],
          ),
        ),
        SpacingSlider(value: spacing, onChanged: onSpacing),
        Text(
          spacing > 0
              ? 'The background shows around the windows, and around fitted pictures.'
              : 'The background shows around fitted pictures. Add spacing to show it around the windows too.',
          style: const TextStyle(fontSize: 12, color: Colors.white54),
        ),
      ],
    );
  }
}

class _Swatch extends StatelessWidget {
  const _Swatch({
    required this.selected,
    required this.label,
    required this.onTap,
    this.color,
    this.child,
  });

  final bool selected;
  final String label;
  final VoidCallback onTap;
  final Color? color;
  final Widget? child;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 10),
      child: Semantics(
        button: true,
        selected: selected,
        label: label,
        child: InkResponse(
          onTap: onTap,
          child: Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color ?? Colors.white10,
              border: Border.all(
                color: selected ? Colors.white : Colors.white24,
                width: selected ? 3 : 1,
              ),
            ),
            child: child,
          ),
        ),
      ),
    );
  }
}

class AudioPanel extends StatelessWidget {
  const AudioPanel({
    super.key,
    required this.project,
    required this.onSourceVolume,
    required this.onMicVolume,
    required this.onSync,
    required this.onDuck,
    required this.onDuckLevel,
    this.onCleanVoice,
    this.onSeparate,
    this.onImportStems,
    this.onStems,
    this.hasElevenLabsKey = false,
  });

  final ReactionProject project;

  /// Switches the cleaned-up voice (ElevenLabs) on or off.
  final ValueChanged<bool>? onCleanVoice;
  final bool hasElevenLabsKey;
  final VoidCallback? onSeparate;
  final VoidCallback? onImportStems;
  final void Function(SourceStems, String?)? onStems;
  final ValueChanged<double> onSourceVolume;
  final ValueChanged<double> onMicVolume;
  final ValueChanged<double> onSync;
  final ValueChanged<bool> onDuck;
  final ValueChanged<double> onDuckLevel;

  @override
  Widget build(BuildContext context) {
    final hasVideo = project.hasSourceVideo;
    final stems = project.edit.stems;
    final canDuck = commentaryIntervals(project).isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (hasVideo)
          SliderRow(
            icon: Icons.movie_outlined,
            label: 'Video',
            value: project.sourceVolume,
            display: '${(project.sourceVolume * 100).round()}%',
            onChanged: onSourceVolume,
          ),
        SliderRow(
          icon: project.standalone ? Icons.audiotrack : Icons.mic_none,
          label: project.standalone ? 'Clip audio' : 'Your mic',
          value: project.micVolume,
          display: '${(project.micVolume * 100).round()}%',
          onChanged: onMicVolume,
        ),
        if (hasVideo && stems == null && onSeparate != null)
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: const Icon(Icons.multitrack_audio),
            title: const Text('Separate vocals and backing'),
            subtitle: const Text('Demucs · Uses your fal.ai account'),
            onTap: onSeparate,
          ),
        if (hasVideo && stems != null && onStems != null) ...[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('Use separated tracks'),
            subtitle: const Text('Switch off to hear the original video. Video volume controls both tracks.'),
            value: stems.enabled,
            onChanged: (v) => onStems!(stems.copyWith(enabled: v), null),
          ),
          if (stems.enabled) ...[
            SliderRow(
              icon: Icons.record_voice_over_outlined,
              label: 'Vocals',
              value: stems.vocals,
              display: '${(stems.vocals * 100).round()}%',
              onChanged: (v) => onStems!(stems.copyWith(vocals: v), 'vocals'),
            ),
            SliderRow(
              icon: Icons.piano_outlined,
              label: 'Backing',
              value: stems.backing,
              display: '${(stems.backing * 100).round()}%',
              onChanged: (v) => onStems!(stems.copyWith(backing: v), 'backing'),
            ),
          ],
        ],
        if (hasVideo && onImportStems != null)
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            leading: const Icon(Icons.folder_open),
            title: const Text('Import vocals and backing'),
            subtitle: const Text('Select two full-length audio files together.'),
            onTap: onImportStems,
          ),
        if (onCleanVoice != null)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            secondary: hasElevenLabsKey || project.edit.cleanVoiceFile != null
                ? null
                : const Tooltip(message: 'Needs an ElevenLabs key', child: Icon(Icons.key_outlined, size: 18)),
            title: const Text('Clean up my voice'),
            subtitle: Text(
              project.edit.whistles?.enhanced != null
                  ? 'ElevenLabs cleanup replaces whistle effects while enabled.'
                  : project.standalone
                      ? 'Sends the clip audio to ElevenLabs for voice cleanup. Music may be removed.'
                      : 'Takes background noise and echo out of your mic with ElevenLabs.',
              style: const TextStyle(fontSize: 12),
            ),
            value: project.edit.cleanVoice,
            onChanged: onCleanVoice,
          ),
        if (hasVideo) ...[
          SliderRow(
            icon: Icons.sync,
            label: 'Sync',
            value: project.syncOffset,
            min: -1,
            max: 1,
            divisions: 40,
            display: '${project.syncOffset >= 0 ? '+' : ''}${project.syncOffset.toStringAsFixed(2)}s',
            onChanged: onSync,
          ),
          const Padding(
            padding: EdgeInsets.only(left: 40),
            child: Text(
              'If your reactions look early or late, slide right to play the video later.',
              style: TextStyle(fontSize: 12, color: Colors.white54),
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: const Text('Lower the video while I talk'),
            subtitle: Text(
              canDuck
                  ? 'Uses your caption timing and recorded voice-overs.'
                  : 'Transcribe your mic or add a voice-over first.',
              style: const TextStyle(fontSize: 12),
            ),
            value: project.edit.captions.duck && canDuck,
            onChanged: canDuck ? onDuck : null,
          ),
          if (project.edit.captions.duck && canDuck)
            SliderRow(
              icon: Icons.volume_down_outlined,
              label: 'While I talk',
              value: project.edit.captions.duckLevel,
              display: '${(project.edit.captions.duckLevel * 100).round()}%',
              onChanged: onDuckLevel,
            ),
        ],
      ],
    );
  }
}

class SliderRow extends StatelessWidget {
  const SliderRow({
    super.key,
    required this.icon,
    required this.label,
    required this.value,
    required this.display,
    required this.onChanged,
    this.min = 0,
    this.max = 1,
    this.divisions,
  });

  final IconData icon;
  final String label;
  final double value;
  final String display;
  final ValueChanged<double> onChanged;
  final double min;
  final double max;
  final int? divisions;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(icon, size: 20, color: Colors.white70),
        const SizedBox(width: 8),
        SizedBox(width: 76, child: Text(label)),
        Expanded(
          child: Slider(
            value: value.clamp(min, max),
            min: min,
            max: max,
            divisions: divisions,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 52,
          child: Text(display, textAlign: TextAlign.right, style: const TextStyle(fontSize: 12)),
        ),
      ],
    );
  }
}

/// Export the current shape, and the exports made so far. Pops true to start exporting.
class ExportSheet extends StatelessWidget {
  const ExportSheet({super.key, required this.project, required this.onOpen, this.onReview});

  final ReactionProject project;
  final ValueChanged<ExportRecord> onOpen;
  final VoidCallback? onReview;

  @override
  Widget build(BuildContext context) {
    final aspect = project.aspect;
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FilledButton.icon(
              onPressed: () => Navigator.of(context).pop(true),
              icon: const Icon(Icons.ios_share),
              label: Text('Export ${aspect.label}  ·  ${aspect.sizeLabel}'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '${aspect.platforms}. Change the shape with the ${aspect.label} button under the preview.',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12, color: Colors.white54),
              ),
            ),
            if (onReview != null)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.fact_check_outlined),
                title: const Text('Review before export'),
                subtitle: Text(
                  project.micVolume == 0 ? 'Camera mic muted · Check your mix' : 'Check commentary, playback and music',
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  Navigator.pop(context, false);
                  onReview!();
                },
              ),
            if (project.exports.isNotEmpty) ...[
              const SizedBox(height: 16),
              const Text('Exports', style: TextStyle(fontWeight: FontWeight.w600)),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 260),
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final e in project.exports)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.play_circle_outline),
                        title: Text('${e.aspect.label}  ·  ${e.aspect.sizeLabel}'),
                        subtitle: Text(formatDate(e.createdAt)),
                        onTap: () {
                          Navigator.of(context).pop(false);
                          onOpen(e);
                        },
                      ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class ExportProgressOverlay extends StatelessWidget {
  const ExportProgressOverlay({super.key, required this.progress, required this.onCancel});

  final double progress;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: ColoredBox(
        color: Colors.black87,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 96,
                height: 96,
                child: CircularProgressIndicator(
                  value: progress > 0 ? progress : null,
                  strokeWidth: 6,
                ),
              ),
              const SizedBox(height: 20),
              Text('Exporting ${(progress * 100).round()}%', style: const TextStyle(fontSize: 18)),
              const SizedBox(height: 8),
              const Text(
                'Keep the app open until it finishes.',
                style: TextStyle(color: Colors.white60),
              ),
              const SizedBox(height: 20),
              OutlinedButton(onPressed: onCancel, child: const Text('Cancel')),
            ],
          ),
        ),
      ),
    );
  }
}

const kTextColors = <int>[
  0xFFFFFF,
  0x000000,
  0xFFD60A,
  0xFF3B30,
  0xFF9500,
  0x34C759,
  0x0A84FF,
  0xFF2D55,
  0xBF5AF2,
];

class CaptionsPanel extends StatelessWidget {
  const CaptionsPanel({
    super.key,
    required this.captions,
    required this.transcribing,
    required this.onTranscribe,
    required this.onChanged,
    required this.onEdit,
    this.onTranslate,
  });

  final Captions captions;
  final bool transcribing;
  final VoidCallback onTranscribe;
  final void Function(Captions captions, {String? group}) onChanged;
  final VoidCallback onEdit;

  /// Translates the captions into another language.
  final VoidCallback? onTranslate;

  @override
  Widget build(BuildContext context) {
    if (!captions.hasTranscript) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Turn what you say into captions. It happens on this iPhone; your voice isn\'t sent anywhere.',
            style: TextStyle(fontSize: 12, color: Colors.white70),
          ),
          const SizedBox(height: 10),
          FilledButton.tonalIcon(
            onPressed: transcribing ? null : onTranscribe,
            icon: transcribing
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.subtitles_outlined),
            label: Text(transcribing ? 'Listening…' : 'Transcribe my voice'),
          ),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          title: Text('Show captions (${captions.cues.length})'),
          value: captions.show,
          onChanged: (v) => onChanged(captions.copyWith(show: v)),
        ),
        SegmentedButton<CaptionLook>(
          segments: const [
            ButtonSegment(value: CaptionLook.classic, label: Text('Classic')),
            ButtonSegment(value: CaptionLook.bold, label: Text('Bold')),
            ButtonSegment(value: CaptionLook.highlight, label: Text('Highlight')),
          ],
          selected: {captions.look},
          onSelectionChanged: (s) => onChanged(captions.copyWith(look: s.first)),
        ),
        if (captions.look == CaptionLook.highlight)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: ColorRow(
              colors: const [0xFFD60A, 0x34C759, 0xFF3B30, 0x0A84FF, 0xFF2D55, 0xBF5AF2],
              value: captions.highlightColor,
              onChanged: (c) => onChanged(captions.copyWith(highlightColor: c)),
            ),
          ),
        SliderRow(
          icon: Icons.vertical_align_center,
          label: 'Position',
          value: captions.cy,
          min: 0.1,
          max: 0.92,
          display: captions.cy < 0.35 ? 'Top' : (captions.cy < 0.65 ? 'Middle' : 'Bottom'),
          onChanged: (v) => onChanged(captions.copyWith(cy: v), group: 'captionPosition'),
        ),
        SliderRow(
          icon: Icons.format_size,
          label: 'Size',
          value: captions.size,
          min: 0.035,
          max: 0.1,
          display: '${(captions.size * 1000).round()}',
          onChanged: (v) => onChanged(captions.copyWith(size: v), group: 'captionSize'),
        ),
        Row(
          children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: onEdit,
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: const Text('Edit text'),
              ),
            ),
            if (onTranslate != null) ...[
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: onTranslate,
                  icon: const Icon(Icons.translate, size: 18),
                  label: const Text('Translate'),
                ),
              ),
            ],
            const SizedBox(width: 8),
            TextButton(
              onPressed: transcribing ? null : onTranscribe,
              child: Text(transcribing ? 'Listening…' : 'Transcribe again'),
            ),
          ],
        ),
      ],
    );
  }
}

class ColorRow extends StatelessWidget {
  const ColorRow({super.key, required this.colors, required this.value, required this.onChanged});

  /// 0xRRGGBB
  final List<int> colors;
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 36,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (final c in colors)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Semantics(
                button: true,
                selected: c == value,
                label: 'Colour',
                child: InkResponse(
                  onTap: () => onChanged(c),
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Color(0xFF000000 | c),
                      border: Border.all(
                        color: c == value ? Colors.white : Colors.white24,
                        width: c == value ? 3 : 1,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Editing the selected overlay: its look, when it shows, and deleting it.
class OverlayPanel extends StatelessWidget {
  const OverlayPanel({
    super.key,
    required this.item,
    required this.onChanged,
    required this.onEditText,
    required this.onStartHere,
    required this.onEndHere,
    required this.onDelete,
    this.onAiEdit,
    this.onAiExpand,
    this.onAiUpscale,
    this.aiNeedsKey = false,
  });

  final OverlayItem item;
  final void Function(OverlayItem item, {String? group}) onChanged;
  final VoidCallback onEditText;
  final VoidCallback onStartHere;
  final VoidCallback onEndHere;
  final VoidCallback onDelete;

  /// fal.ai tools for a picture: change it with words, widen it to a new shape, make it sharper.
  final VoidCallback? onAiEdit;
  final VoidCallback? onAiExpand;
  final VoidCallback? onAiUpscale;

  /// No fal.ai key yet: the tools show a key and ask for one.
  final bool aiNeedsKey;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!item.isMedia) ...[
          Row(
            children: [
              Expanded(
                child: Text(
                  item.text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              TextButton.icon(
                onPressed: onEditText,
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: const Text('Edit'),
              ),
            ],
          ),
          SegmentedButton<TextLook>(
            segments: const [
              ButtonSegment(value: TextLook.plain, label: Text('Plain')),
              ButtonSegment(value: TextLook.outline, label: Text('Outline')),
              ButtonSegment(value: TextLook.box, label: Text('Box')),
            ],
            selected: {item.textLook},
            onSelectionChanged: (s) => onChanged(item.copyWith(textLook: s.first)),
          ),
          const SizedBox(height: 8),
          ColorRow(colors: kTextColors, value: item.color, onChanged: (c) => onChanged(item.copyWith(color: c))),
        ] else
          SliderRow(
            icon: Icons.opacity,
            label: 'Opacity',
            value: item.opacity,
            min: 0.1,
            display: '${(item.opacity * 100).round()}%',
            onChanged: (v) => onChanged(item.copyWith(opacity: v), group: 'opacity'),
          ),
        SliderRow(
          icon: Icons.photo_size_select_large,
          label: 'Size',
          value: item.size,
          min: OverlayItem.minSize,
          max: item.isMedia ? 1 : 0.2,
          display: '${(item.size * 100).round()}',
          onChanged: (v) => onChanged(item.copyWith(size: v), group: 'overlaySize'),
        ),
        Row(
          children: [
            Expanded(
              child: Text(
                '${formatDuration(item.start)} – ${formatDuration(item.end)} of the take',
                style: const TextStyle(fontSize: 12, color: Colors.white70),
              ),
            ),
            TextButton(onPressed: onStartHere, child: const Text('Start here')),
            TextButton(onPressed: onEndHere, child: const Text('End here')),
          ],
        ),
        if (item.type == OverlayType.image && onAiEdit != null)
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (aiNeedsKey) const Tooltip(message: 'Needs a fal.ai key', child: Icon(Icons.key_outlined, size: 16)),
              OutlinedButton.icon(
                onPressed: onAiEdit,
                icon: const Icon(Icons.auto_fix_high, size: 18),
                label: const Text('Edit with words'),
              ),
              OutlinedButton.icon(
                onPressed: onAiExpand,
                icon: const Icon(Icons.open_in_full, size: 18),
                label: const Text('Expand'),
              ),
              OutlinedButton.icon(
                onPressed: onAiUpscale,
                icon: const Icon(Icons.hd_outlined, size: 18),
                label: const Text('Upscale'),
              ),
            ],
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: onDelete,
            icon: const Icon(Icons.delete_outline, size: 18),
            label: Text('Delete ${item.isMedia ? (item.type == OverlayType.video ? 'video' : 'picture') : 'text'}'),
          ),
        ),
      ],
    );
  }
}

class AdjustPanel extends StatelessWidget {
  const AdjustPanel({
    super.key,
    required this.target,
    required this.sourceShown,
    required this.adjust,
    required this.onTarget,
    required this.onChanged,
    this.onAutoEnhance,
    this.onLightFace,
    this.analyzing = false,
  });

  final PaneKind target;
  final bool sourceShown;
  final Adjust adjust;
  final ValueChanged<PaneKind> onTarget;
  final void Function(Adjust adjust, {String? group}) onChanged;

  /// Looks at the current frame and sets the light, colour and sharpness to suit it.
  final VoidCallback? onAutoEnhance;

  /// Brightens your face if it sits too dark (camera only).
  final VoidCallback? onLightFace;
  final bool analyzing;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (sourceShown) SegmentedButton<PaneKind>(
          segments: [
            ButtonSegment(
              value: PaneKind.source,
              label: const Text('Video'),
              icon: const Icon(Icons.movie_outlined),
              enabled: sourceShown,
            ),
            const ButtonSegment(value: PaneKind.camera, label: Text('Camera'), icon: Icon(Icons.person_outline)),
          ],
          selected: {target},
          onSelectionChanged: (s) => onTarget(s.first),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          children: [
            for (final e in Adjust.presets.entries)
              ChoiceChip(
                label: Text(e.key),
                selected: adjust.look == e.value,
                onSelected: (_) => onChanged(adjust.withLook(e.value)),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            FilledButton.tonalIcon(
              onPressed: analyzing ? null : onAutoEnhance,
              icon: analyzing
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.auto_fix_high, size: 18),
              label: const Text('Auto enhance'),
            ),
            if (target == PaneKind.camera)
              FilledButton.tonalIcon(
                onPressed: analyzing ? null : onLightFace,
                icon: const Icon(Icons.light_mode_outlined, size: 18),
                label: const Text('Light my face'),
              ),
          ],
        ),
        if (target == PaneKind.camera)
          SliderRow(
            icon: Icons.face_retouching_natural,
            label: 'Smooth skin',
            value: adjust.smooth,
            display: '${(adjust.smooth * 100).round()}%',
            onChanged: (v) => onChanged(adjust.copyWith(smooth: v), group: 'smooth'),
          ),
        SliderRow(
          icon: Icons.wb_shade_outlined,
          label: 'Shadows',
          value: adjust.shadows,
          display: '${(adjust.shadows * 100).round()}%',
          onChanged: (v) => onChanged(adjust.copyWith(shadows: v), group: 'shadows'),
        ),
        SliderRow(
          icon: Icons.wb_sunny_outlined,
          label: 'Highlights',
          value: adjust.highlights,
          display: '${(adjust.highlights * 100).round()}%',
          onChanged: (v) => onChanged(adjust.copyWith(highlights: v), group: 'highlights'),
        ),
        SliderRow(
          icon: Icons.color_lens_outlined,
          label: 'Vibrance',
          value: adjust.vibrance,
          display: '${(adjust.vibrance * 100).round()}%',
          onChanged: (v) => onChanged(adjust.copyWith(vibrance: v), group: 'vibrance'),
        ),
        SliderRow(
          icon: Icons.details,
          label: 'Sharpen',
          value: adjust.sharpen,
          display: '${(adjust.sharpen * 100).round()}%',
          onChanged: (v) => onChanged(adjust.copyWith(sharpen: v), group: 'sharpen'),
        ),
        SliderRow(
          icon: Icons.brightness_6_outlined,
          label: 'Brightness',
          value: adjust.brightness,
          min: -1,
          display: adjust.brightness.toStringAsFixed(2),
          onChanged: (v) => onChanged(adjust.copyWith(brightness: v), group: 'brightness'),
        ),
        SliderRow(
          icon: Icons.contrast,
          label: 'Contrast',
          value: adjust.contrast,
          min: 0.5,
          max: 1.5,
          display: adjust.contrast.toStringAsFixed(2),
          onChanged: (v) => onChanged(adjust.copyWith(contrast: v), group: 'contrast'),
        ),
        SliderRow(
          icon: Icons.palette_outlined,
          label: 'Saturation',
          value: adjust.saturation,
          max: 2,
          display: adjust.saturation.toStringAsFixed(2),
          onChanged: (v) => onChanged(adjust.copyWith(saturation: v), group: 'saturation'),
        ),
        SliderRow(
          icon: Icons.thermostat_outlined,
          label: 'Warmth',
          value: adjust.warmth,
          min: -1,
          display: adjust.warmth.toStringAsFixed(2),
          onChanged: (v) => onChanged(adjust.copyWith(warmth: v), group: 'warmth'),
        ),
      ],
    );
  }
}

/// Asks for a line of text; null when cancelled.
Future<String?> askText(BuildContext context, {required String title, String initial = ''}) =>
    showDialog<String>(context: context, builder: (_) => _TextDialog(title: title, initial: initial));

class _TextDialog extends StatefulWidget {
  const _TextDialog({required this.title, required this.initial});

  final String title;
  final String initial;

  @override
  State<_TextDialog> createState() => _TextDialogState();
}

class _TextDialogState extends State<_TextDialog> {
  // Owned by the dialog, so it lives until the dialog has finished closing.
  late final TextEditingController _controller = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        maxLines: 3,
        minLines: 1,
        textCapitalization: TextCapitalization.sentences,
        decoration: const InputDecoration(hintText: 'Type something'),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.of(context).pop(_controller.text), child: const Text('Done')),
      ],
    );
  }
}

/// Edits every caption's text. Pops the new cues (an emptied caption is removed), or null.
class CaptionEditor extends StatefulWidget {
  const CaptionEditor({super.key, required this.cues});

  final List<CaptionCue> cues;

  @override
  State<CaptionEditor> createState() => _CaptionEditorState();
}

class _CaptionEditorState extends State<CaptionEditor> {
  late final List<TextEditingController> _controllers = [
    for (final c in widget.cues) TextEditingController(text: c.text),
  ];

  @override
  void dispose() {
    for (final c in _controllers) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 0),
              child: Row(
                children: [
                  const Expanded(child: Text('Captions', style: TextStyle(fontWeight: FontWeight.w600))),
                  TextButton(
                    onPressed: () => Navigator.of(context).pop([
                      for (var i = 0; i < widget.cues.length; i++)
                        if (_controllers[i].text.trim().isNotEmpty)
                          widget.cues[i].withText(_controllers[i].text.trim()),
                    ]),
                    child: const Text('Done'),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView.builder(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                itemCount: widget.cues.length,
                itemBuilder: (context, i) => Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: TextField(
                    controller: _controllers[i],
                    decoration: InputDecoration(
                      isDense: true,
                      labelText: formatDuration(widget.cues[i].start),
                      border: const OutlineInputBorder(),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The video's own timing: where it starts, and going back to how it was recorded.
class VideoPanel extends StatelessWidget {
  const VideoPanel({
    super.key,
    required this.startsAt,
    required this.videoLength,
    required this.edited,
    required this.onStartsAt,
    required this.onReset,
  });

  /// Seconds into the video where it starts.
  final double startsAt;
  final double videoLength;
  final bool edited;
  final ValueChanged<double> onStartsAt;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final max = videoLength > 1 ? videoLength - 0.5 : 1.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SliderRow(
          icon: Icons.first_page,
          label: 'Starts at',
          value: startsAt.clamp(0.0, max),
          max: max,
          display: formatDuration(startsAt),
          onChanged: onStartsAt,
        ),
        const Text(
          'Skip the beginning of the video, or show more of it. Tap the video\'s strip on the timeline '
          'to pause, skip, speed up or end a part of it while your camera keeps going.',
          style: TextStyle(fontSize: 12, color: Colors.white54),
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: edited ? onReset : null,
            icon: const Icon(Icons.restart_alt, size: 18),
            label: const Text('Back to how it was recorded'),
          ),
        ),
      ],
    );
  }
}
