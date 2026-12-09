import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/export_builder.dart';
import 'package:reaction_studio/core/models/audio_items.dart';
import 'package:reaction_studio/core/models/overlays.dart';
import 'package:reaction_studio/core/models/take_edit.dart';

import 'models_test.dart' show sampleProject;

AudioItem sound(AudioKind kind, {double start = 0, double duration = 2, double fileDuration = 10, bool loop = false}) =>
    AudioItem(
      id: kind.name,
      kind: kind,
      file: 'projects/p1/sounds/${kind.name}.m4a',
      name: kind.name,
      start: start,
      duration: duration,
      fileDuration: fileDuration,
      loop: loop,
    );

void main() {
  group('where an added sound plays', () {
    test('a sound effect stays with its moment of the take when earlier parts are cut', () {
      expect(sound(AudioKind.effect).followsCuts, isTrue);
      for (final k in [AudioKind.music, AudioKind.voiceover, AudioKind.speech, AudioKind.extracted]) {
        expect(sound(k).followsCuts, isFalse, reason: k.name);
      }
      final effect = sound(AudioKind.effect, start: 5, duration: 1);
      // 2–4 s of the take is cut.
      final pieces = audioPieces(effect, const [TakeClip(0, 2), TakeClip(4, 12)]);
      expect(pieces, [const AudioPiece(3, 0, 1)]);
    });

    test('a sound effect is shortened where its stretch of the take is cut', () {
      final effect = sound(AudioKind.effect, start: 1, duration: 4);
      final pieces = audioPieces(effect, const [TakeClip(0, 2), TakeClip(4, 12)]);
      // 1–2 s of the take, then 4–5 s: played back to back, from the matching places in the file.
      expect(pieces, [const AudioPiece(1, 0, 1), const AudioPiece(2, 3, 1)]);
    });

    test('a sound in a cut-out stretch is not heard', () {
      expect(audioPieces(sound(AudioKind.effect, start: 2.5, duration: 1), const [TakeClip(0, 2), TakeClip(4, 12)]), isEmpty);
    });

    test('music sits on the finished video and is not chopped by cuts', () {
      final music = sound(AudioKind.music, start: 1, duration: 6);
      final pieces = audioPieces(music, const [TakeClip(0, 2), TakeClip(4, 12)]);
      expect(pieces, [const AudioPiece(1, 0, 6)]);
    });

    test('looping music starts over when the file runs out', () {
      final music = sound(AudioKind.music, duration: 9, fileDuration: 4, loop: true).copyWith(trimStart: 1);
      final pieces = audioPieces(music, const [TakeClip(0, 12)]);
      expect(pieces, [const AudioPiece(0, 1, 3), const AudioPiece(3, 0, 4), const AudioPiece(7, 0, 2)]);
    });

    test('a sound that does not loop stops at the end of its file', () {
      final music = sound(AudioKind.music, duration: 9, fileDuration: 4);
      expect(audioPieces(music, const [TakeClip(0, 12)]), [const AudioPiece(0, 0, 4)]);
    });

    test('music past the end of the video is cut off', () {
      final music = sound(AudioKind.music, start: 10, duration: 5);
      expect(audioPieces(music, const [TakeClip(0, 12)]), [const AudioPiece(10, 0, 2)]);
    });

    test('fades go on the first and last pieces, only where the sound really starts and ends', () {
      final music = sound(AudioKind.music, duration: 8, fileDuration: 3, loop: true).copyWith(fadeIn: 0.5, fadeOut: 1);
      final pieces = audioPieces(music, const [TakeClip(0, 12)]);
      expect(pieces.first.fadeIn, 0.5);
      expect(pieces.first.fadeOut, 0);
      expect(pieces.last.fadeOut, 1);
      expect(pieces.last.fadeIn, 0);
      // Cut off by the end of the video: no fade-out there.
      final long = sound(AudioKind.music, start: 10, duration: 5).copyWith(fadeOut: 1);
      expect(audioPieces(long, const [TakeClip(0, 12)]).single.fadeOut, 0);
    });

    test('new sounds get the settings that suit their kind', () {
      final music = AudioItem.added(id: 'm', kind: AudioKind.music, file: 'f', name: 'n', start: 0, fileDuration: 30);
      expect((music.volume < 0.5, music.duck, music.loop, music.followsCuts), (true, true, true, false));
      final voice = AudioItem.added(id: 'v', kind: AudioKind.voiceover, file: 'f', name: 'n', start: 3, fileDuration: 4);
      expect((voice.volume, voice.duck, voice.loop, voice.followsCuts, voice.duration), (1.0, false, false, false, 4.0));
    });

    test('overlapping sounds go on separate rows', () {
      expect(packRows(const [(0, 4), (1, 2), (3, 5), (4.5, 6)]), [0, 1, 1, 0]);
    });
  });

  group('the take edit keeps added sounds', () {
    test('round-trips through JSON with the cleaned-up voice', () {
      final edit = TakeEdit(audio: [sound(AudioKind.music, loop: true).copyWith(volume: 0.3, fadeIn: 0.5, duck: true)])
          .withCleanVoice('projects/p1/voice_clean.mp3', on: true);
      final back = TakeEdit.fromJson(edit.toJson());
      expect(back, edit);
      expect(back.voiceFile, 'projects/p1/voice_clean.mp3');
      expect(back.withCleanVoice(back.cleanVoiceFile, on: false).voiceFile, isNull);
      // An older project without sounds still reads.
      expect(TakeEdit.fromJson(const {}).audio, isEmpty);
    });

    test('changing one sound replaces it in place', () {
      final edit = TakeEdit(audio: [sound(AudioKind.effect), sound(AudioKind.music)]);
      final next = edit.withSound(edit.sound('music')!.copyWith(volume: 0.1));
      expect(next.audio.map((a) => a.id), ['effect', 'music']);
      expect(next.sound('music')!.volume, 0.1);
    });
  });

  group('the export request carries the sounds', () {
    test('pieces on the output clock, ducking from the transcript, and the cleaned-up voice', () {
      final base = sampleProject();
      final project = base.copyWith(
        edit: TakeEdit(
          clips: const [TakeClip(0, 2), TakeClip(4, 12)],
          audio: [
            sound(AudioKind.effect, start: 5, duration: 1),
            sound(AudioKind.music, duration: 20).copyWith(duck: true, volume: 0.35, fadeOut: 1),
          ],
          captions: const Captions(words: [CaptionWord('Hello', 1, 1.5), CaptionWord('there', 5, 5.5)], show: false),
        ).withCleanVoice('projects/p1/clean.mp3', on: true),
      );
      final req = buildExportRequest(
        project: project,
        aspect: project.aspect,
        spec: project.layoutFor(project.aspect),
        sourcePath: '/s.mp4',
        cameraPath: '/c.mov',
        outputPath: '/o.mp4',
        resolve: (f) => '/docs/$f',
      );
      final clips = req.audioClips!;
      expect(clips, hasLength(2));
      final effect = clips.firstWhere((c) => c.path.endsWith('effect.m4a'));
      expect((effect.at, effect.from, effect.duration, effect.duck), (3.0, 0.0, 1.0, false));
      final music = clips.firstWhere((c) => c.path.endsWith('music.m4a'));
      // The finished video is 10 s long, so 20 s of music is cut to 10 with no fade-out.
      expect((music.at, music.duration, music.volume, music.duck, music.fadeOut), (0.0, 10.0, 0.35, true, 0.0));
      expect(music.path, '/docs/projects/p1/sounds/music.m4a');
      expect(req.musicDuck!.starts, [1, 5]);
      expect(req.musicDuck!.level, kMusicDuckLevel);
      expect(req.micAudioPath, '/docs/projects/p1/clean.mp3');
    });

    test('nothing is lowered without a transcript, and the camera sound stays', () {
      final base = sampleProject();
      final project = base.copyWith(edit: TakeEdit(audio: [sound(AudioKind.music).copyWith(duck: true)]));
      final req = buildExportRequest(
        project: project,
        aspect: project.aspect,
        spec: project.layoutFor(project.aspect),
        sourcePath: '/s.mp4',
        cameraPath: '/c.mov',
        outputPath: '/o.mp4',
      );
      expect(req.musicDuck, isNull);
      expect(req.micAudioPath, isNull);
    });
  });
}
