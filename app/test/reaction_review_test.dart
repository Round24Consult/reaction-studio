import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/core/ai/acrcloud_client.dart';
import 'package:reaction_studio/core/export_builder.dart';
import 'package:reaction_studio/core/features.dart';
import 'package:reaction_studio/core/models/audio_items.dart';
import 'package:reaction_studio/core/models/overlays.dart';
import 'package:reaction_studio/core/models/reaction_project.dart';
import 'package:reaction_studio/core/models/take_edit.dart';
import 'package:reaction_studio/core/reaction_review.dart';
import 'package:reaction_studio/core/source_timing.dart';
import 'package:reaction_studio/core/timeline.dart';
import 'package:reaction_studio/features/editor/review_sheet.dart';

import 'models_test.dart' show sampleProject;

ExportRequest request(ReactionProject p) => buildExportRequest(
  project: p,
  aspect: p.aspect,
  spec: p.layoutFor(p.aspect),
  sourcePath: p.sourceFile,
  cameraPath: p.cameraFile,
  outputPath: '',
  resolve: (s) => '/docs/$s',
);

TakeAnalysisSpec heard(List<MomentSpec> moments, {double level = 0.1, bool available = true}) =>
    TakeAnalysisSpec(step: 0.25, loudness: [level], moments: moments, classified: available);

MomentSpec label(String kind, double start, double end) =>
    MomentSpec(start: start, end: end, kind: kind, confidence: 0.9);

void main() {
  final p = sampleProject().copyWith(syncOffset: 0);

  test('music and singing in the mix never count as creator speech', () {
    final r = ReactionReview(
      p,
      voice: heard([], level: 0),
      mix: heard([label('speech', 0, 1), label('music', 1, 3), label('singing', 2, 4), label('music', 8, 13)]),
    );
    expect(r.music, [(start: 1.0, end: 4.0), (start: 8.0, end: 12.0)]);
    expect(r.voiceSilent, isTrue);
    expect(r.speech, isEmpty);
    expect(r.longestPlay, 6);
    expect(r.gaps, [(start: 6.0, end: 12.0), (start: 0.0, end: 4.0)]);
    expect(peakDb(r.mix), closeTo(-20, 0.01));
  });

  test('speech windows merge, subtract from playback and rank gaps by length', () {
    final r = ReactionReview(
      p,
      voice: heard([label('speech', 7, 9), label('speech', 3, 7.5), label('speech', 11, 13)]),
    );
    expect(r.speech, [(start: 3.0, end: 9.0), (start: 11.0, end: 12.0)]);
    expect(r.gaps, [(start: 0.0, end: 3.0), (start: 9.0, end: 11.0)]);
    expect(ReactionReview(p, voice: heard([], available: false)).gaps, isEmpty);
  });

  test('cuts, captions, muted mic and photo reactions', () {
    final edit = TakeEdit(
      clips: const [TakeClip(1, 3), TakeClip(7, 11)],
      captions: const Captions(words: [CaptionWord('one', 1, 2), CaptionWord('cut', 4, 5), CaptionWord('two', 9, 10)]),
    );
    final r = ReactionReview(p.copyWith(edit: edit), voice: heard([]));
    expect(r.duration, 6);
    expect(r.longestPlay, 6);
    expect(r.speech, [(start: 0.0, end: 1.0), (start: 4.0, end: 5.0)]);
    expect(r.pauseRanges, [(1.0, 2.0), (9.0, 10.0)]);
    expect(ReactionReview(p.copyWith(edit: edit, micVolume: 0), voice: heard([], level: 0)).speech, isEmpty);
    final photo = ReactionProject.fromJson(p.toJson()..['sourceIsImage'] = true);
    expect(ReactionReview(photo, voice: heard([])).playback, isEmpty);
  });

  test('separated tracks survive serialization, caption edits, time changes and export', () {
    const stems = SourceStems(['voice.wav', 'a.wav', 'b.wav', 'c.wav'], backing: 0.25);
    final edited = p.edit.copyWith(stems: stems).withCleanVoice('mine.mp3', on: true).withSourceTiming(baseTiming(p));
    final restored = TakeEdit.fromJson(edited.toJson());
    expect(restored, edited);
    final req = request(p.copyWith(edit: restored));
    expect(req.sourceAudioPaths, stems.files.map((s) => '/docs/$s'));
    expect(req.sourceAudioGains, [1, 0.25, 0.25, 0.25]);
    expect(req.micAudioPath, '/docs/mine.mp3');
    expect(
      request(p.copyWith(edit: restored.copyWith(stems: stems.copyWith(enabled: false)))).sourceAudioPaths,
      isNull,
    );
    expect(request(p).sourceAudioGains, isNull);
  });

  test('voice-over ducking follows kept time across cuts without a transcript', () {
    final voice = AudioItem.added(
      id: 'v',
      kind: AudioKind.voiceover,
      file: 'voice',
      name: 'talk',
      start: 1,
      fileDuration: 3,
    );
    final edit = TakeEdit(
      clips: const [TakeClip(0, 2), TakeClip(7, 11)],
      audio: [voice],
      captions: const Captions(duck: true),
    );
    final req = request(p.copyWith(edit: edit, micVolume: 0));
    expect(req.duck!.starts, [1, 7]);
    expect(req.duck!.ends, [2, 9]);
    expect(request(p.copyWith(edit: edit.copyWith(audio: [voice.copyWith(volume: 0)]))).duck, isNull);
  });

  test('pause resumes the same frame even over an existing pause and repeated action', () {
    final base = baseTiming(p);
    const speech = [(3.0, 6.0), (5.0, 7.0)];
    final edited = pauseForCommentary(base, speech, 0);
    expect(sourceAt(edited, 3), 3);
    expect(sourceAt(edited, 6.5), 3);
    expect(sourceAt(edited, 8), 4);
    expect(sourceAt(edited, 12), 8);
    expect(pauseForCommentary(edited, speech, 0), edited);
    final fast = pauseForCommentary(const [Segment(0, 10, 1, freeze: false, speed: 2)], [(2.5, 4.5)], 0.5);
    expect(sourceAt(fast, 3), 5);
    expect(sourceAt(fast, 5), 7);
  });

  test('replay begins at the playhead and never goes before source zero', () {
    final base = baseTiming(p);
    final edited = replaySource(base, 9, 3);
    expect(sourceAt(edited, 8.5), 6.5);
    expect(sourceAt(edited, 9), 4);
    expect(sourceAt(edited, 10), 5);
    expect(sourceAt(replaySource(base, 1, 3), 1), 0);
    expect(replaySource(base, 4.5, 3), base);
  });

  test('music sampling handles short and long exports and always reaches the end', () {
    expect(musicSamples(0), isEmpty);
    expect(musicSamples(2), [(start: 0.0, length: 2.0)]);
    final s = musicSamples(57);
    expect(s.length, 6);
    expect(s.first.start, 0);
    for (var i = 1; i < s.length; i++) {
      expect(s[i].start - s[i - 1].start, lessThanOrEqualTo(10));
    }
    expect(s.last.start, 47);
    expect(musicSamples(3600).length, 8);
    expect(musicSamples(3600).last.start, 3590);
  });

  testWidgets('review exposes a seek action and respects disabled tools', (tester) async {
    ReviewChoice? result;
    final r = ReactionReview(p, voice: heard([], level: 0), mix: heard([]));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () async {
                result = await showModalBottomSheet<ReviewChoice>(
                  context: ctx,
                  isScrollControlled: true,
                  builder: (_) => ReviewReport(
                    review: r,
                    features: const FeatureFlags({'ai.acrcloud': false, 'edit.sounds': false}),
                    request: request(p),
                    position: 0,
                  ),
                );
              },
              child: const Text('Review'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(find.text('Check music'), findsNothing);
    expect(find.text('Voice-over'), findsNothing);
    expect(find.textContaining('No audible signal'), findsOneWidget);
    final gap = find.text('0:06 – 0:12');
    await tester.ensureVisible(gap);
    await tester.tap(gap);
    await tester.pumpAndSettle();
    expect(result!.action, ReviewAction.seek);
    expect(result!.at, 6);
  });
}
