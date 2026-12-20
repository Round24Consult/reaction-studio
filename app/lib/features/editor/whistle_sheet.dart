import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:reaction_composer/reaction_composer.dart';

import '../../core/models/take_edit.dart';
import '../../core/models/whistles.dart';
import '../common/format.dart';

typedef WhistleChoice = ({WhistleTrack track, double? seek});

class WhistleSheet extends StatefulWidget {
  const WhistleSheet({
    super.key,
    required this.track,
    required this.clips,
    required this.position,
    required this.cleanVoice,
    required this.muted,
  });
  final WhistleTrack track;
  final List<TakeClip> clips;
  final double position;
  final bool cleanVoice;
  final bool muted;
  @override
  State<WhistleSheet> createState() => _WhistleSheetState();
}

class _WhistleSheetState extends State<WhistleSheet> {
  late final notes = [...widget.track.notes];
  late final excluded = {...widget.track.excluded};
  late var preset = widget.track.preset;
  late var level = widget.track.level;
  double output(double t) => takeToOutput(widget.clips, t);

  void apply([double? seek]) {
    final track = WhistleTrack(notes: notes, excluded: excluded, preset: preset, level: level);
    Navigator.pop<WhistleChoice>(context, (track: track, seek: seek));
  }

  String stamp(double t) => '${formatDuration(t)}.${(t * 10).floor() % 10}';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hint = theme.textTheme.bodySmall?.copyWith(color: Colors.white70);
    final visible = [
      for (final (i, n) in notes.indexed)
        if (output(n.end) > output(n.start)) i,
    ]..sort((a, b) => notes[a].start.compareTo(notes[b].start));
    final count = visible.where((i) => !excluded.contains(i)).length;
    final start = outputToTake(widget.clips, widget.position);
    final end = outputToTake(widget.clips, widget.position + 2);
    final add =
        end > start && !visible.any((i) => !excluded.contains(i) && notes[i].start <= start && notes[i].end >= end);
    final solo = preset == WhistlePreset.solo;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text('Whistle Studio', style: theme.textTheme.titleLarge)),
                IconButton(tooltip: 'Cancel', onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
              ],
            ),
            Expanded(
              child: ListView(
                children: [
                  Text('Camera mic  ·  On device  ·  $count selected', style: hint),
                  if (widget.muted)
                    const Text(
                      'Mic muted. Turn it up in Audio to hear these edits.',
                      style: TextStyle(color: Colors.amberAccent),
                    ),
                  if (widget.cleanVoice)
                    const Text(
                      'Applying a pitch effect switches off voice cleanup.',
                      style: TextStyle(color: Colors.amberAccent),
                    ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final p in WhistlePreset.values)
                        ChoiceChip(
                          label: Text(p.name[0].toUpperCase() + p.name.substring(1)),
                          selected: p == preset,
                          onSelected: (_) => setState(() => preset = p),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(switch (preset) {
                    WhistlePreset.natural => 'Keep the original mic tone.',
                    WhistlePreset.clear => 'Bring the whistle forward with a gentle pitch-following boost.',
                    WhistlePreset.studio => 'Add presence and a short room echo.',
                    WhistlePreset.concert => 'Add presence and a stronger echo.',
                    WhistlePreset.solo => 'Highlight your whistle and mute the backing during each phrase.',
                  }, style: hint),
                  const SizedBox(height: 18),
                  Text(
                    'Backing during whistles  ·  ${solo ? 0 : (100 * level).round()}%',
                    style: theme.textTheme.titleSmall,
                  ),
                  Slider(
                    value: solo ? 0 : level,
                    divisions: 20,
                    onChanged: solo ? null : (v) => setState(() => level = v),
                  ),
                  Text(
                    'Affects the source and added tracks with ducking enabled. At 100% the backing stays unchanged.',
                    style: hint,
                  ),
                  const Divider(height: 30),
                  Text('Pitch and markers', style: theme.textTheme.titleMedium),
                  Text(
                    visible.isEmpty ? 'No clear whistle found in this edit. Mark a phrase at the playhead.' : 'High tones can be mistaken for whistling. Uncheck any mistakes. Tap a time to apply and jump there.',
                    style: hint,
                  ),
                  OutlinedButton.icon(
                    onPressed: add
                        ? () => setState(() => notes.add(WhistleSpec(start: start, end: end, hz: [])))
                        : null,
                    icon: const Icon(Icons.add),
                    label: Text('Mark ${stamp(widget.position)} – ${stamp(output(end))}'),
                  ),
                  Text(
                    'Manual markers control backing only. Start at the playhead and cover up to two seconds.',
                    style: hint,
                  ),
                  for (final i in visible) _phrase(i),
                ],
              ),
            ),
            FilledButton(onPressed: apply, child: const Text('Apply to edit')),
          ],
        ),
      ),
    );
  }

  Widget _phrase(int i) {
    final n = notes[i];
    final hz = n.hz.where((v) => v > 0).toList();
    final selected = !excluded.contains(i);
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Checkbox(
        value: selected,
        onChanged: (_) => setState(() {
          if (selected) {
            excluded.add(i);
          } else {
            excluded.remove(i);
          }
        }),
      ),
      title: Text('${stamp(output(n.start))} – ${stamp(output(n.end))}'),
      subtitle: Text(hz.isEmpty ? 'Manual marker' : '${hz.reduce(math.min).round()}–${hz.reduce(math.max).round()} Hz'),
      trailing: hz.isEmpty
          ? const Icon(Icons.arrow_forward)
          : CustomPaint(size: const Size(72, 36), painter: _Pitch(n.hz, selected)),
      onTap: () => apply(output(n.start)),
    );
  }
}

class _Pitch extends CustomPainter {
  _Pitch(this.hz, this.active);
  final List<double> hz;
  final bool active;
  @override
  void paint(Canvas canvas, Size size) {
    final ink = Paint()
      ..color = active ? Colors.amberAccent : Colors.white38
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    Offset? prev;
    for (final (i, f) in hz.indexed) {
      if (f <= 0) {
        prev = null;
        continue;
      }
      final y = (math.log(f / 600) / math.log(4000 / 600)).clamp(0, 1);
      final point = Offset(size.width * i / math.max(1, hz.length - 1), size.height * (1 - y));
      canvas.drawLine(prev ?? point, point, ink);
      prev = point;
    }
  }

  @override
  bool shouldRepaint(_Pitch old) => hz != old.hz || active != old.active;
}
