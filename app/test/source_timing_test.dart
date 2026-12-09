import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/export_builder.dart';
import 'package:reaction_studio/core/models/export_preset.dart';
import 'package:reaction_studio/core/models/reaction_project.dart';
import 'package:reaction_studio/core/models/take_edit.dart';
import 'package:reaction_studio/core/source_timing.dart';
import 'package:reaction_studio/core/timeline.dart';

import 'models_test.dart' show sampleProject;

/// Normalized like the editor does, for a 12 s take and a 30 s video.
List<Segment> tidy(List<Segment> s) => normalizeTiming(s, takeDuration: 12, sourceDuration: 30);

/// The take covers 0..12 with no gaps or overlaps.
void expectCovers(List<Segment> s, [double take = 12]) {
  expect(s.first.camStart, 0);
  expect(s.last.camEnd, closeTo(take, 1e-9));
  for (var i = 0; i + 1 < s.length; i++) {
    expect(s[i].camEnd, closeTo(s[i + 1].camStart, 1e-9));
  }
}

void main() {
  // Plays 0-4, pauses 4-6 on frame 4, plays 6-12 from 4.
  const recorded = [
    Segment(0, 4, 0, freeze: false),
    Segment(4, 6, 4, freeze: true),
    Segment(6, 12, 4, freeze: false),
  ];

  test('normalizing fills gaps, clips to the take and holds the last frame', () {
    final s = normalizeTiming(
      const [Segment(-1, 2, 0, freeze: false), Segment(3, 20, 25, freeze: false)],
      takeDuration: 12,
      sourceDuration: 30,
    );
    expectCovers(s);
    expect(s[0], const Segment(0, 2, 1, freeze: false), reason: 'starts 1 s into the video');
    expect(s[1], const Segment(2, 3, 3, freeze: true), reason: 'gap holds the frame reached');
    expect(s[2], const Segment(3, 8, 25, freeze: false), reason: 'plays until the video ends');
    expect(s[3], const Segment(8, 12, 30, freeze: true), reason: 'then holds the last frame');
  });

  test('split keeps the picture continuous and refuses tiny pieces', () {
    final s = splitTiming(recorded, 2);
    expect(s.length, 4);
    expect(s[0], const Segment(0, 2, 0, freeze: false));
    expect(s[1], const Segment(2, 4, 2, freeze: false));
    expect(splitTiming(recorded, 3.95), recorded);
  });

  test('pausing holds the frame, and the video carries on afterwards without skipping', () {
    final s = tidy(setPaused(splitTiming(recorded, 2), 1, true));
    expectCovers(s);
    expect(s[1], const Segment(2, 4, 2, freeze: true));
    expect(s.last.sourceStart, 2, reason: 'the last part now starts where the video stopped');
    expect(sourceAt(s, 12), 8);
  });

  test('playing a pause continues the video and nothing repeats', () {
    final s = tidy(setPaused(recorded, 1, false));
    expect(s[1], const Segment(4, 6, 4, freeze: false));
    expect(s[2].sourceStart, 6, reason: 'what followed moves on by the 2 s now played');
    expect(sourceAt(s, 12), 12);
  });

  test('skipping drops that part of the video', () {
    final s = tidy(skipPiece(recorded, 0));
    expect(s[0].sourceStart, 4, reason: 'the first 4 s of video are skipped');
    expect(s[1], const Segment(4, 6, 8, freeze: true));
    expect(s[2].sourceStart, 8);
    expect(skipPiece(recorded, 1), recorded, reason: 'a pause has nothing to skip');
  });

  test('speed uses more video in the same time and the rest carries on from there', () {
    final s = tidy(setSpeed(recorded, 0, 2));
    expect(s[0], const Segment(0, 4, 0, freeze: false, speed: 2));
    expect(s[1].sourceStart, 8, reason: 'the pause holds the frame 2x reached');
    expect(s[2].sourceStart, 8);
    expect(sourceAt(s, 2), 4);
    final slow = tidy(setSpeed(recorded, 0, 0.5));
    expect(slow[1].sourceStart, 2);
    expect(setSpeed(recorded, 1, 2), recorded, reason: 'a pause has no speed');
  });

  test('a fast stretch that runs out of video holds its last frame', () {
    final s = normalizeTiming(
      setSpeed(const [Segment(0, 12, 20, freeze: false)], 0, 3),
      takeDuration: 12,
      sourceDuration: 30,
    );
    expect(s[0].camEnd, closeTo(10 / 3, 1e-9));
    expect(s[1], Segment(10 / 3, 12, 30, freeze: true));
  });

  test('running out of video is never saved as a pause', () {
    // A 10 s video recorded with play all through a 12 s take: plays 0-10, then holds 10.
    final project = sampleProject().copyWith(syncOffset: 0);
    final short = ReactionProject.fromJson(project.toJson()..['sourceDuration'] = 10.0);
    final base = baseTiming(short);
    expect(base.where((s) => s.freeze && s.sourceStart == 10), isEmpty, reason: 'no saved hold at the end');
    // Speed the start up, then pause it: the video still plays on to its end afterwards.
    List<Segment> save(List<Segment> s) =>
        normalizeTiming(s, takeDuration: 12, sourceDuration: 10, holdAtEnd: false);
    var timing = save(setSpeed(base, 0, 2));
    timing = save(setPaused(timing, 0, true));
    final shown = sourceSegments(short.copyWith(edit: TakeEdit(sourceTiming: timing)));
    expectCovers(shown);
    expect(shown.where((s) => s.freeze && s.sourceStart > 0 && s.sourceStart < 10), isEmpty,
        reason: 'no pause appears in the middle of the video');
  });

  test('the video can start later or earlier, never before its beginning', () {
    final later = startVideoAt(recorded, 10);
    expect([for (final s in later) s.sourceStart], [10, 14, 14]);
    expect(startVideoAt(later, 0), recorded);
    expect([for (final s in startVideoAt(skipPiece(recorded, 0), -5)) s.sourceStart], [0, 4, 4]);
  });

  test('ending the video holds the frame from there to the end', () {
    final s = tidy(endVideoAt(recorded, 8));
    expectCovers(s);
    expect(s.last, const Segment(8, 12, 6, freeze: true));
    expect(sourceAt(s, 11), 6);
  });

  test('edited timing follows the sync slider and goes into the export request', () {
    final base = sampleProject().copyWith(syncOffset: 0);
    final edited = base.copyWith(edit: TakeEdit(sourceTiming: tidy(setSpeed(baseTiming(base), 0, 2))));
    expect(baseTiming(edited).first.speed, 2);
    final shifted = sourceSegments(edited.copyWith(syncOffset: 0.5));
    expectCovers(shifted);
    expect(shifted.first.freeze, isTrue, reason: 'the video starts 0.5 s later');
    expect(shifted[1].camStart, 0.5);
    expect(shifted[1].speed, 2);
    final req = buildExportRequest(
      project: edited,
      aspect: AspectPreset.portrait916,
      spec: edited.layoutFor(AspectPreset.portrait916),
      sourcePath: '/s.mp4',
      cameraPath: '/c.mov',
      outputPath: '/o.mp4',
    );
    expect(req.segments.first.speed, 2);
    expect(req.segments.last.speed, isNull, reason: 'normal speed is left out');
    expect(ReactionProject.fromJson(edited.toJson()).edit, edited.edit);
    expect(TakeEdit.fromJson(edited.edit.toJson()).withSourceTiming(null).sourceTiming, isNull);
  });

  test('unedited takes keep the recorded timing exactly', () {
    final p = sampleProject();
    expect(
      sourceSegments(p),
      buildSegments(p.events, cameraDuration: p.cameraDuration, sourceDuration: p.sourceDuration, offset: p.syncOffset),
    );
  });
}
