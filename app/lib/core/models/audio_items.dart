import 'dart:math' as math;

import 'take_edit.dart';

/// What an added sound is. Sound effects stay with the moment of the take they were added
/// at; everything else sits on the finished video's clock, so cutting the take doesn't chop
/// it (a voice-over is recorded against the finished video).
enum AudioKind { music, effect, voiceover, speech, extracted }

/// A sound added over the take: music, a sound effect, a voice-over, generated speech, or the
/// sound of another video.
class AudioItem {
  const AudioItem({
    required this.id,
    required this.kind,
    required this.file,
    required this.name,
    required this.start,
    required this.duration,
    required this.fileDuration,
    this.trimStart = 0,
    this.volume = 1,
    this.fadeIn = 0,
    this.fadeOut = 0,
    this.duck = false,
    this.loop = false,
  });

  /// A new sound of [kind] with that kind's usual settings.
  factory AudioItem.added({
    required String id,
    required AudioKind kind,
    required String file,
    required String name,
    required double start,
    required double fileDuration,
    double? duration,
  }) {
    final music = kind == AudioKind.music;
    final background = music || kind == AudioKind.extracted;
    return AudioItem(
      id: id,
      kind: kind,
      file: file,
      name: name,
      start: start,
      duration: duration ?? fileDuration,
      fileDuration: fileDuration,
      volume: switch (kind) {
        AudioKind.music => 0.35,
        AudioKind.effect => 0.8,
        AudioKind.extracted => 0.6,
        AudioKind.voiceover || AudioKind.speech => 1,
      },
      fadeIn: music ? 0.5 : 0,
      fadeOut: background ? 1 : 0,
      duck: background,
      loop: music,
    );
  }

  final String id;
  final AudioKind kind;

  /// Relative to the documents folder.
  final String file;

  /// Shown on the timeline.
  final String name;

  /// When it starts: on the finished video's clock if [followsCuts] is false, else take clock.
  final double start;

  /// How long it plays, in seconds. Longer than the file only when it [loop]s.
  final double duration;

  /// Length of the whole file.
  final double fileDuration;

  /// Where in the file it starts, in seconds.
  final double trimStart;

  /// 0..1
  final double volume;
  final double fadeIn;
  final double fadeOut;

  /// Lowered while you talk.
  final bool duck;

  /// Starts again from the top when the file runs out.
  final bool loop;

  static const double minDuration = 0.2;

  /// True: stays with the moment of the take (take clock). False: finished-video clock.
  bool get followsCuts => kind == AudioKind.effect;

  double get end => start + duration;

  /// Longest it can play from [trimStart] without looping.
  double get available => math.max(0, fileDuration - trimStart);

  AudioItem copyWith({
    double? start,
    double? duration,
    double? trimStart,
    double? volume,
    double? fadeIn,
    double? fadeOut,
    bool? duck,
    bool? loop,
    String? name,
  }) => AudioItem(
    id: id,
    kind: kind,
    file: file,
    name: name ?? this.name,
    start: start ?? this.start,
    duration: duration ?? this.duration,
    fileDuration: fileDuration,
    trimStart: trimStart ?? this.trimStart,
    volume: volume ?? this.volume,
    fadeIn: fadeIn ?? this.fadeIn,
    fadeOut: fadeOut ?? this.fadeOut,
    duck: duck ?? this.duck,
    loop: loop ?? this.loop,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'kind': kind.name,
    'file': file,
    'name': name,
    'start': start,
    'duration': duration,
    'fileDuration': fileDuration,
    'trimStart': trimStart,
    'volume': volume,
    'fadeIn': fadeIn,
    'fadeOut': fadeOut,
    'duck': duck,
    'loop': loop,
  };

  factory AudioItem.fromJson(Map<String, dynamic> j) => AudioItem(
    id: j['id'] as String,
    kind: AudioKind.values.firstWhere((k) => k.name == j['kind'], orElse: () => AudioKind.effect),
    file: j['file'] as String,
    name: j['name'] as String? ?? '',
    start: (j['start'] as num).toDouble(),
    duration: (j['duration'] as num).toDouble(),
    fileDuration: (j['fileDuration'] as num?)?.toDouble() ?? (j['duration'] as num).toDouble(),
    trimStart: (j['trimStart'] as num?)?.toDouble() ?? 0,
    volume: (j['volume'] as num?)?.toDouble() ?? 1,
    fadeIn: (j['fadeIn'] as num?)?.toDouble() ?? 0,
    fadeOut: (j['fadeOut'] as num?)?.toDouble() ?? 0,
    duck: j['duck'] as bool? ?? false,
    loop: j['loop'] as bool? ?? false,
  );

  @override
  bool operator ==(Object other) =>
      other is AudioItem &&
      other.id == id &&
      other.kind == kind &&
      other.file == file &&
      other.name == name &&
      other.start == start &&
      other.duration == duration &&
      other.fileDuration == fileDuration &&
      other.trimStart == trimStart &&
      other.volume == volume &&
      other.fadeIn == fadeIn &&
      other.fadeOut == fadeOut &&
      other.duck == duck &&
      other.loop == loop;

  @override
  int get hashCode =>
      Object.hash(id, kind, file, name, start, duration, fileDuration, trimStart, volume, fadeIn, fadeOut, duck, loop);
}

/// A stretch of an added sound in the finished video: from [at] (output seconds), [duration]
/// seconds of its file starting at [from].
class AudioPiece {
  const AudioPiece(this.at, this.from, this.duration, {this.fadeIn = 0, this.fadeOut = 0});

  final double at;
  final double from;
  final double duration;
  final double fadeIn;
  final double fadeOut;

  double get end => at + duration;

  @override
  bool operator ==(Object other) =>
      other is AudioPiece &&
      (other.at - at).abs() < 1e-9 &&
      (other.from - from).abs() < 1e-9 &&
      (other.duration - duration).abs() < 1e-9 &&
      other.fadeIn == fadeIn &&
      other.fadeOut == fadeOut;

  @override
  int get hashCode => Object.hash(at, from, duration, fadeIn, fadeOut);

  @override
  String toString() =>
      'AudioPiece(at ${at.toStringAsFixed(3)}, from ${from.toStringAsFixed(3)}, ${duration.toStringAsFixed(3)}s)';
}

/// Where [item] plays in the finished video, given the kept [clips] (take clock): one piece per
/// stretch it survives in and per time a looping file starts over. The first piece fades in,
/// the last fades out.
List<AudioPiece> audioPieces(AudioItem item, List<TakeClip> clips) {
  final total = outputDuration(clips);
  // Output-clock stretches, each with where in the item (seconds from its start) it begins.
  final spans = <(double at, double offset, double length)>[];
  if (item.followsCuts) {
    var outStart = 0.0;
    for (final c in clips) {
      final s = math.max(item.start, c.start);
      final e = math.min(item.end, c.end);
      if (e - s > 0.01) spans.add((outStart + s - c.start, s - item.start, e - s));
      outStart += c.duration;
    }
  } else {
    final s = math.max(0.0, item.start);
    final e = math.min(total, item.end);
    if (e - s > 0.01) spans.add((s, s - item.start, e - s));
  }
  // Split where the file runs out: a looping sound starts over, any other stops.
  final pieces = <AudioPiece>[];
  final first = item.available;
  for (final (at, offset, length) in spans) {
    var done = 0.0;
    while (length - done > 0.01) {
      final into = offset + done; // seconds since the item started
      double from;
      double left;
      if (into < first) {
        from = item.trimStart + into;
        left = first - into;
      } else if (item.loop && item.fileDuration > 0.05) {
        final lap = (into - first) % item.fileDuration;
        from = lap;
        left = item.fileDuration - lap;
      } else {
        break;
      }
      final take = math.min(left, length - done);
      if (take > 0.01) pieces.add(AudioPiece(at + done, from, take));
      done += take;
    }
  }
  if (pieces.isEmpty) return pieces;
  AudioPiece withFades(AudioPiece p, {double fadeIn = 0, double fadeOut = 0}) =>
      AudioPiece(p.at, p.from, p.duration, fadeIn: fadeIn, fadeOut: fadeOut);
  // Fade in only if the item's own start survived, and out only if its own end did.
  final startsHere = item.followsCuts
      ? clips.any((c) => item.start >= c.start && item.start < c.end)
      : item.start >= 0;
  final endsHere = item.followsCuts
      ? clips.any((c) => item.end > c.start && item.end <= c.end + 1e-6)
      : item.end <= total + 1e-6;
  final last = pieces.length - 1;
  pieces[0] = withFades(pieces[0], fadeIn: startsHere ? item.fadeIn : 0, fadeOut: last == 0 && endsHere ? item.fadeOut : 0);
  if (last > 0) pieces[last] = withFades(pieces[last], fadeOut: endsHere ? item.fadeOut : 0);
  return pieces;
}

/// Where [item] shows on the timeline (output clock): from its first piece to its last.
(double, double)? audioSpan(AudioItem item, List<TakeClip> clips) {
  final pieces = audioPieces(item, clips);
  if (pieces.isEmpty) return null;
  return (pieces.first.at, pieces.last.end);
}

/// Spreads overlapping stretches over rows: each takes the first row free at its start.
/// Returns a row per stretch, in the same order.
List<int> packRows(List<(double, double)> spans) {
  final order = [for (var i = 0; i < spans.length; i++) i]..sort((a, b) => spans[a].$1.compareTo(spans[b].$1));
  final rowEnds = <double>[];
  final rows = List<int>.filled(spans.length, 0);
  for (final i in order) {
    var row = rowEnds.indexWhere((end) => end <= spans[i].$1);
    if (row < 0) {
      row = rowEnds.length;
      rowEnds.add(spans[i].$2);
    } else {
      rowEnds[row] = spans[i].$2;
    }
    rows[i] = row;
  }
  return rows;
}

/// Full-length source tracks, with vocals first. File paths are relative to Documents.
class SourceStems {
  const SourceStems(this.files, {this.enabled = true, this.vocals = 1, this.backing = 0});

  final List<String> files;
  final bool enabled;
  final double vocals;
  final double backing;

  List<double> get gains => [vocals, for (final _ in files.skip(1)) backing];

  SourceStems copyWith({bool? enabled, double? vocals, double? backing}) => SourceStems(
    files,
    enabled: enabled ?? this.enabled,
    vocals: vocals ?? this.vocals,
    backing: backing ?? this.backing,
  );

  Map<String, dynamic> toJson() => {'files': files, 'enabled': enabled, 'vocals': vocals, 'backing': backing};

  static SourceStems? fromJson(Object? data) {
    if (data is! Map || data['files'] is! List) return null;
    final files = (data['files'] as List).whereType<String>().toList();
    if (files.length < 2 || files.any((s) => s.isEmpty)) return null;
    return SourceStems(
      files,
      enabled: data['enabled'] == true,
      vocals: (data['vocals'] as num? ?? 1).clamp(0, 1).toDouble(),
      backing: (data['backing'] as num? ?? 0).clamp(0, 1).toDouble(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is SourceStems &&
      enabled == other.enabled &&
      vocals == other.vocals &&
      backing == other.backing &&
      files.length == other.files.length &&
      files.asMap().entries.every((e) => other.files[e.key] == e.value);

  @override
  int get hashCode => Object.hash(Object.hashAll(files), enabled, vocals, backing);
}
