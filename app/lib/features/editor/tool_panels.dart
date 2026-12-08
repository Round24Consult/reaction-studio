import 'package:flutter/material.dart';

import '../../core/models/layout_spec.dart';
import '../../core/models/reaction_project.dart';
import '../../core/models/take_edit.dart';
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
  const LayoutPanel({super.key, required this.spec, required this.onChanged});

  final LayoutSpec spec;
  final void Function(LayoutSpec spec, {String? group}) onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutPicker(value: spec.type, onChanged: (t) => onChanged(spec.copyWith(type: t))),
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
              label: const Text('Fill camera'),
              selected: spec.cameraFill,
              onSelected: (v) => onChanged(spec.copyWith(cameraFill: v)),
            ),
            FilterChip(
              label: const Text('Mirror camera'),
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
        const Text(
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
        SegmentedButton<PaneKind>(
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
  });

  final ReactionProject project;
  final ValueChanged<double> onSourceVolume;
  final ValueChanged<double> onMicVolume;
  final ValueChanged<double> onSync;

  @override
  Widget build(BuildContext context) {
    final hasVideo = !project.sourceIsImage;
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
          icon: Icons.mic_none,
          label: 'Your mic',
          value: project.micVolume,
          display: '${(project.micVolume * 100).round()}%',
          onChanged: onMicVolume,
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
  const ExportSheet({super.key, required this.project, required this.onOpen});

  final ReactionProject project;
  final ValueChanged<ExportRecord> onOpen;

  @override
  Widget build(BuildContext context) {
    final aspect = project.aspect;
    return SafeArea(
      child: Padding(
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
