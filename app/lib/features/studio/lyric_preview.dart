import 'package:flutter/material.dart';

import '../../core/lyric_roll.dart';
import '../../core/status_card.dart';
import '../common/format.dart';

class LyricPreview extends StatefulWidget {
  const LyricPreview({super.key, required this.spec, required this.card, required this.onAdjust});
  final StatusSpec spec;
  final Size card;
  final void Function(int, double) onAdjust;

  @override
  State<LyricPreview> createState() => _LyricPreviewState();
}

class _LyricPreviewState extends State<LyricPreview> with SingleTickerProviderStateMixin {
  late LyricRoll roll;
  late final AnimationController clock;

  @override
  void initState() {
    super.initState();
    roll = LyricRoll(widget.spec, widget.card);
    clock = AnimationController(
      vsync: this,
      duration: Duration(seconds: roll.seconds),
    )..forward();
  }

  @override
  void dispose() {
    clock.dispose();
    roll.dispose();
    super.dispose();
  }

  void update({int? seconds, double? size}) {
    setState(() {
      final playing = clock.isAnimating;
      clock.stop();
      final old = roll;
      roll = LyricRoll(old.spec.copyWith(scrollSeconds: seconds ?? old.seconds, lyricSize: size), widget.card);
      old.dispose();
      clock.duration = Duration(seconds: roll.seconds);
      if (playing) clock.forward();
      widget.onAdjust(roll.seconds, roll.spec.lyricSize);
    });
  }

  @override
  Widget build(BuildContext context) {
    final duration = roll.seconds;
    final hint = Theme.of(context).textTheme.bodySmall;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text('Scrolling lyrics', style: Theme.of(context).textTheme.titleLarge)),
                TextButton(onPressed: () => Navigator.pop(context), child: const Text('Edit text')),
              ],
            ),
            Expanded(
              child: ListView(
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(16),
                    child: AspectRatio(
                      aspectRatio: roll.size.aspectRatio,
                      child: CustomPaint(key: const Key('lyrics-preview'), painter: _Rehearsal(roll, clock)),
                    ),
                  ),
                  AnimatedBuilder(
                    animation: clock,
                    builder: (context, _) => Row(
                      children: [
                        IconButton(
                          tooltip: clock.isAnimating ? 'Pause preview' : 'Play preview',
                          onPressed: () => setState(() {
                            if (clock.isAnimating) {
                              clock.stop();
                            } else {
                              clock.forward(from: clock.isCompleted ? 0 : null);
                            }
                          }),
                          icon: Icon(clock.isAnimating ? Icons.pause : Icons.play_arrow),
                        ),
                        Expanded(
                          child: Slider(value: clock.value, onChanged: (v) => clock.value = v),
                        ),
                        Text(
                          '${formatDuration(clock.value * duration)} / ${formatDuration(duration.toDouble())}',
                          style: hint,
                        ),
                      ],
                    ),
                  ),
                  const Divider(),
                  Row(
                    children: [
                      const Expanded(
                        child: Text('Scroll duration', style: TextStyle(fontWeight: FontWeight.w600)),
                      ),
                      IconButton(
                        tooltip: 'One second faster',
                        onPressed: duration <= 3 ? null : () => update(seconds: duration - 1),
                        icon: const Icon(Icons.remove_circle_outline),
                      ),
                      Text(formatDuration(duration.toDouble()), style: Theme.of(context).textTheme.titleMedium),
                      IconButton(
                        tooltip: 'One second slower',
                        onPressed: duration >= 600 ? null : () => update(seconds: duration + 1),
                        icon: const Icon(Icons.add_circle_outline),
                      ),
                    ],
                  ),
                  Slider(
                    value: duration.toDouble(),
                    min: 3,
                    max: 600,
                    divisions: 597,
                    label: formatDuration(duration.toDouble()),
                    onChanged: (v) => update(seconds: v.round()),
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final s in [15, 30, 60])
                        ActionChip(
                          label: Text('${s}s'),
                          onPressed: () => update(seconds: s),
                        ),
                      ActionChip(
                        label: const Text('Auto'),
                        onPressed: () => update(seconds: roll.suggestedSeconds),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      const Text('Text size'),
                      Expanded(
                        child: Slider(
                          value: roll.spec.lyricSize,
                          min: .052,
                          max: .112,
                          divisions: 12,
                          onChanged: (v) => update(size: v),
                        ),
                      ),
                      Text('${roll.lineCount} lines', style: hint),
                    ],
                  ),
                  Text(
                    'Longer time scrolls more slowly. The text starts after the countdown. Tap it during recording to pause or resume.',
                    style: hint,
                  ),
                  const SizedBox(height: 12),
                ],
              ),
            ),
            FilledButton.icon(
              key: const Key('lyrics-create'),
              onPressed: () => Navigator.pop(context, roll.spec.copyWith(scrollSeconds: duration)),
              icon: const Icon(Icons.videocam_outlined),
              label: const Text('Use scrolling lyrics'),
            ),
          ],
        ),
      ),
    );
  }
}

class _Rehearsal extends CustomPainter {
  _Rehearsal(this.roll, this.clock) : super(repaint: clock);
  final LyricRoll roll;
  final AnimationController clock;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.scale(size.width / roll.size.width);
    roll.paintText(canvas, roll.offset(clock.value * roll.seconds));
    roll.paintGuide(canvas);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_Rehearsal oldDelegate) => roll != oldDelegate.roll || clock != oldDelegate.clock;
}
