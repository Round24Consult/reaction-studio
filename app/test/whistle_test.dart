import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_composer/reaction_composer.dart';
import 'package:reaction_studio/core/models/take_edit.dart';
import 'package:reaction_studio/core/models/whistles.dart';
import 'package:reaction_studio/core/reaction_review.dart';
import 'package:reaction_studio/features/editor/whistle_sheet.dart';

import 'models_test.dart' show sampleProject;
import 'reaction_review_test.dart' show heard, label, request;

void main() {
  final p = sampleProject().copyWith(syncOffset: 0);
  final track = WhistleTrack(
    notes: [
      WhistleSpec(start: 1, end: 2, hz: [1000, 1050, 1090, 1120]),
      WhistleSpec(start: 4, end: 5, hz: []),
      WhistleSpec(start: 7, end: 9, hz: [800]),
    ],
    excluded: {2},
    preset: WhistlePreset.studio,
    enhanced: 'mic.caf',
  );
  final project = p.copyWith(edit: p.edit.copyWith(whistles: track));

  test('saved markers, exclusions and alternate mic survive reopening and cleanup', () {
    final copy = TakeEdit.fromJson(jsonDecode(jsonEncode(project.edit.toJson())));
    expect(copy, project.edit);
    expect(copy.hashCode, project.edit.hashCode);
    expect(copy.withCleanVoice('voice.mp3', on: true).voiceFile, 'voice.mp3');
    expect(copy.withCleanVoice('voice.mp3', on: false).voiceFile, 'mic.caf');
    expect(copy.withCleanVoice('voice.mp3', on: true).whistles, track);
    expect(TakeEdit.fromJson({}).whistles, isNull);
  });
  test('ducking ignores exclusions and muted mic, solo only mutes backing', () {
    final mix = request(project);
    expect(mix.whistleDuck!.starts, [1, 4]);
    expect(mix.whistleDuck!.level, 0.5);
    expect(mix.micAudioPath, '/docs/mic.caf');
    expect(request(project.copyWith(micVolume: 0)).whistleDuck, isNull);
    expect(WhistleTrack(notes: track.notes, preset: WhistlePreset.solo).duck!.level, 0);
    expect(WhistleTrack(notes: track.notes, level: 1).duck, isNull);
    expect(request(p).whistleDuck, isNull);
  });
  test('edited clock, manual markers, and CSV exclude cuts and rejected notes', () {
    final cut = project.copyWith(edit: project.edit.copyWith(clips: [const TakeClip(1.5, 3), const TakeClip(4, 10)]));
    final r = ReactionReview(cut, voice: heard([label('speech', 0, 1), label('whistling', 4, 5)]));
    expect(r.whistles, [(start: 0.0, end: 0.5), (start: 1.5, end: 2.5)]);
    expect(r.speech, [(start: 0.5, end: 1.0)]);
    expect(r.solo, [(start: 1.5, end: 2.5)]);
    expect(r.gaps.first, (start: 3.5, end: 7.5));
    expect(r.markerCsv, contains('1.500,2.500,whistle_without_source'));
    expect(r.markerCsv, contains('0.500,1.000,speech'));
    expect(ReactionReview(project.copyWith(micVolume: 0)).whistles, isEmpty);
  });
  test('automatic labels before scan and loud mix suggestion', () {
    final mic = heard([label('whistling', 0, 1)]);
    expect(ReactionReview(p, voice: mic, mix: heard([], level: 0.3)).soloSuggestion, 0);
    expect(ReactionReview(p, voice: mic, mix: heard([])).soloSuggestion, isNull);
    expect(ReactionReview(project, voice: mic).whistles.first.start, 1);
  });

  testWidgets('pick solo, correct pitch markers and apply as one edit', (tester) async {
    WhistleChoice? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showModalBottomSheet<WhistleChoice>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => WhistleSheet(
                    track: track,
                    clips: const [TakeClip(0, 12)],
                    position: 6,
                    muted: false,
                    cleanVoice: false,
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Solo'));
    await tester.pumpAndSettle();
    expect(tester.widget<Slider>(find.byType(Slider)).value, 0);
    await tester.ensureVisible(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Apply to edit'));
    await tester.pumpAndSettle();
    expect(result!.track.excluded, {0, 2});
    expect(result!.track.backing, 0);
    expect(result!.track.enhanced, isNull);
    expect(track.excluded, {2});
  });
}
