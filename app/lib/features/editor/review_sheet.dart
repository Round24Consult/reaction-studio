import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:flutter/services.dart';
import 'package:reaction_composer/reaction_composer.dart';

import '../../core/features.dart';
import '../../core/models/reaction_project.dart';
import '../../core/reaction_review.dart';
import '../../core/source_timing.dart';
import '../common/format.dart';
import '../common/music_check.dart';

enum ReviewAction { seek, record, audio, pause, duck, whistle, solo }

typedef ReviewChoice = ({ReviewAction action, double at, ReactionReview review});

class ReviewSheet extends StatefulWidget {
  const ReviewSheet({
    super.key,
    required this.project,
    required this.composer,
    required this.request,
    required this.features,
    required this.position,
  });
  final ReactionProject project;
  final ReactionComposer composer;
  final ExportRequest Function(ReactionProject) request;
  final FeatureFlags features;
  final double position;

  @override
  State<ReviewSheet> createState() => _ReviewSheetState();
}

class _ReviewSheetState extends State<ReviewSheet> {
  late final _analysis = listenToEdit(widget.project, widget.composer, widget.request, active: () => mounted);

  @override
  Widget build(BuildContext context) => FutureBuilder<ReactionReview>(
    future: _analysis,
    builder: (context, snapshot) {
      final error = snapshot.error;
      return ReviewReport(
        review: snapshot.data ?? ReactionReview(widget.project),
        features: widget.features,
        position: widget.position,
        request: widget.request(widget.project),
        loading: snapshot.connectionState != ConnectionState.done,
        error: error == null
            ? null
            : error is PlatformException
            ? error.message ?? 'Audio unavailable.'
            : 'Could not analyze the audio. Try again.',
      );
    },
  );
}

class ReviewReport extends StatelessWidget {
  const ReviewReport({
    super.key,
    required this.review,
    required this.features,
    required this.position,
    required this.request,
    this.loading = false,
    this.error,
  });
  final ReactionReview review;
  final FeatureFlags features;
  final double position;
  final ExportRequest request;
  final bool loading;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final p = review.project;
    final theme = Theme.of(context);
    final title = theme.textTheme.titleMedium;
    final hint = theme.textTheme.bodySmall?.copyWith(color: Colors.white70);
    final mic = peakDb(review.voice);
    final mix = peakDb(review.mix);
    final corr = review.mix?.correlation;
    final sounds = features.on(AppFeature.editSounds);
    final canDuck = commentaryIntervals(p).isNotEmpty;
    final musicKnown = review.mix?.classified == true;
    final voiceKnown = review.speechKnown;
    final playing = review.playback.isNotEmpty;
    void choose(ReviewAction action, [double? at]) =>
        Navigator.pop<ReviewChoice>(context, (action: action, at: at ?? position, review: review));
    String length(double s) => s > 0 && s < 1 ? '<1s' : formatDuration(s);
    Widget line(String name, List<Span> spans, Color color, {bool known = true}) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(child: Text(name, style: theme.textTheme.labelLarge)),
              Text(
                known ? length(secondsOf(spans)) : '—',
                style: TextStyle(color: color, fontWeight: FontWeight.bold),
              ),
            ],
          ),
          const SizedBox(height: 5),
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: CustomPaint(size: const Size(double.infinity, 9), painter: _Track(spans, review.duration, color)),
          ),
        ],
      ),
    );
    Widget note(IconData icon, String message) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: Colors.amberAccent),
          const SizedBox(width: 9),
          Expanded(child: Text(message)),
        ],
      ),
    );
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: Text('Reaction review', style: theme.textTheme.titleLarge)),
                IconButton(tooltip: 'Close', onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
              ],
            ),
            Text('${length(review.duration)}  ·  Current edit  ·  On device', style: hint),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 4),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.055),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                children: [
                  if (!p.sourceIsImage) line('Source playing', review.playback, theme.colorScheme.primary),
                  line('Your speech', review.speech, Colors.tealAccent, known: voiceKnown),
                  line(
                    'Whistle',
                    review.whistles,
                    Colors.amberAccent,
                    known: p.edit.whistles != null || review.voice?.classified == true,
                  ),
                  line('Music or singing', review.music, Colors.lightBlueAccent, known: musicKnown),
                ],
              ),
            ),
            const SizedBox(height: 12),
            if (loading) ...[
              const LinearProgressIndicator(),
              const SizedBox(height: 8),
              const Text('Listening to your mic, voice-overs and final mix…'),
            ] else if (error != null)
              note(Icons.info_outline, error!)
            else ...[
              if (p.micVolume == 0) note(Icons.mic_off_outlined, 'Your camera mic is muted. Voice-overs still play.'),
              if (review.voiceSilent)
                note(
                  Icons.volume_off_outlined,
                  'No audible signal on your mic or voice-over tracks. Check Audio or record a voice-over.',
                )
              else if (!voiceKnown)
                note(Icons.info_outline, 'Speech detection was unavailable. Listen back to check your voice.')
              else if (review.speech.isEmpty && review.whistles.isEmpty)
                note(
                  Icons.record_voice_over_outlined,
                  'No speech detected on your tracks. Consider explaining what stood out to you.',
                )
              else if (mic != null && mix != null && mic < mix - 15)
                note(
                  Icons.volume_down,
                  'Your voice track peaks well below the mix. Listen back and adjust the levels in Audio.',
                ),
              if (!musicKnown)
                note(Icons.info_outline, 'Music detection was unavailable on this device.')
              else if (review.music.isNotEmpty)
                note(
                  Icons.music_note,
                  'The mix contains possible music or singing. Check permission for the performance and the song.',
                ),
              if (playing) Text('Longest continuous playback  ·  ${length(review.longestPlay)}'),
              if (mic != null)
                Text('Mic + voice-over peak  ·  ${review.voiceSilent ? "Silent" : "${mic.round()} dBFS"}', style: hint),
              if (corr != null) Text('Mix / source correlation  ·  ${corr.toStringAsFixed(3)}', style: hint),
              const SizedBox(height: 6),
              Text(
                'Speech is estimated from ${review.usesCaptions ? "caption timing and voice tracks" : "your mic and voice-overs"}. '
                'Background sounds can be misclassified. '
                '${corr == null ? "" : "Correlation near 1 means similar waveforms. "}'
                'These checks cannot predict claims or monetization.',
                style: hint,
              ),
              if (review.whistles.isNotEmpty) ...[
                const SizedBox(height: 16),
                Text('Whistle performance', style: title),
                Text(
                  '${length(secondsOf(review.whistles))} total  ·  ${length(secondsOf(review.solo))} with source paused or muted',
                  style: hint,
                ),
                Text(
                  p.edit.whistles == null
                      ? 'Estimated from mic and voice-over labels. Open Whistle to check the camera mic pitch.'
                      : 'From your saved camera mic markers. Other sounds can overlap.',
                  style: hint,
                ),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final s in review.whistles.take(8))
                      ActionChip(
                        avatar: const Icon(Icons.graphic_eq),
                        label: Text(formatDuration(s.start)),
                        onPressed: () => choose(ReviewAction.seek, s.start),
                      ),
                  ],
                ),
                if (review.soloSuggestion case final double at)
                  if (features.on(AppFeature.editVideo))
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.pause_circle_outline),
                      title: Text('Pause source for 4s at ${formatDuration(at)}'),
                      subtitle: const Text(
                        'The mix is louder than your mic here. Give your whistle room. This shifts later footage and may trim the ending.',
                      ),
                      onTap: () => choose(ReviewAction.solo, at),
                    ),
              ],
              if (review.gaps.isNotEmpty) ...[
                const SizedBox(height: 18),
                Text('Where to add commentary', style: title),
                Text('Playback without detected speech or whistling. Tap a time to review it.', style: hint),
                for (final gap in review.gaps.take(3))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.play_circle_outline),
                    title: Text('${formatDuration(gap.start)} – ${formatDuration(gap.end)}'),
                    onTap: () => choose(ReviewAction.seek, gap.start),
                    trailing: sounds && review.duration - gap.start >= 0.5
                        ? IconButton(
                            tooltip: 'Record voice-over here',
                            icon: const Icon(Icons.mic_none),
                            onPressed: () => choose(ReviewAction.record, gap.start),
                          )
                        : null,
                  ),
              ],
              if (review.music.isNotEmpty) ...[
                const SizedBox(height: 12),
                Text('Music in the mix', style: title),
                Wrap(
                  spacing: 8,
                  children: [
                    for (final m in review.music.take(8))
                      ActionChip(
                        label: Text('${formatDuration(m.start)} – ${formatDuration(m.end)}'),
                        onPressed: () => choose(ReviewAction.seek, m.start),
                      ),
                  ],
                ),
                if (review.music.length > 8)
                  Text('Showing the first 8 of ${review.music.length} sections.', style: hint),
              ],
            ],
            const Divider(height: 28),
            Text('Edit your reaction', style: title),
            if (features.on(AppFeature.editAudio))
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.graphic_eq),
                title: const Text('Whistle Studio'),
                subtitle: const Text('Check pitch, adjust backing and mark phrases'),
                onTap: () => choose(ReviewAction.whistle),
              ),
            if (!loading && error == null)
              Builder(
                builder: (anchor) => TextButton.icon(
                  icon: const Icon(Icons.ios_share),
                  label: const Text('Export markers as CSV'),
                  onPressed: () async {
                    final box = anchor.findRenderObject() as RenderBox;
                    try {
                      await SharePlus.instance.share(
                        ShareParams(
                          files: [XFile.fromData(utf8.encode(review.markerCsv), mimeType: 'text/csv')],
                          fileNameOverrides: ['reaction-markers.csv'],
                          sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
                        ),
                      );
                    } catch (_) {
                      if (anchor.mounted) {
                        ScaffoldMessenger.of(anchor)
                            .showSnackBar(const SnackBar(content: Text('Could not share markers.')));
                      }
                    }
                  },
                ),
              ),
            Text(
              'YouTube Checks can surface copyright matches before publishing. Reused content is assessed separately for monetization.',
              style: hint,
            ),
            if (playing && features.on(AppFeature.editVideo) && voiceKnown && review.speech.isNotEmpty)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.pause_circle_outline),
                title: const Text('Pause source while I talk'),
                subtitle: const Text(
                  'Resume after each detected phrase. This shifts later footage and may trim the ending. Undo restores it.',
                ),
                onTap: () => choose(ReviewAction.pause),
              ),
            if (playing &&
                features.on(AppFeature.editAudio) &&
                !p.edit.captions.duck &&
                (canDuck ||
                    (p.micVolume > 0 && !p.edit.captions.hasTranscript && features.on(AppFeature.editCaptions))))
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.volume_down),
                title: const Text('Lower source while I talk'),
                subtitle: Text(
                  canDuck
                      ? 'Use caption timing and recorded voice-overs.'
                      : 'Transcribe your mic on this iPhone to find the words.',
                ),
                onTap: () => choose(ReviewAction.duck),
              ),
            Wrap(
              spacing: 8,
              children: [
                if (features.on(AppFeature.editAudio))
                  TextButton.icon(
                    onPressed: () => choose(ReviewAction.audio),
                    icon: const Icon(Icons.tune),
                    label: const Text('Audio'),
                  ),
                if (sounds)
                  TextButton.icon(
                    onPressed: () => choose(ReviewAction.record),
                    icon: const Icon(Icons.mic_none),
                    label: const Text('Voice-over'),
                  ),
                if (features.on(AppFeature.aiAcrCloud) && !loading)
                  MusicCheck(duration: review.duration, request: request, onSeek: (t) => choose(ReviewAction.seek, t)),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Track extends CustomPainter {
  _Track(this.spans, this.duration, this.color);
  final List<Span> spans;
  final double duration;
  final Color color;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.white12);
    if (duration <= 0) return;
    final paint = Paint()..color = color;
    for (final span in spans) {
      canvas.drawRect(
        Rect.fromLTRB(size.width * span.start / duration, 0, size.width * span.end / duration, size.height),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_Track old) => old.spans != spans || old.duration != duration || old.color != color;
}
