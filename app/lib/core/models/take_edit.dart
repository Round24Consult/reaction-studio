import 'dart:math' as math;

import 'audio_items.dart';
import 'effects.dart';
import 'overlays.dart';
import 'segment.dart';
import 'whistles.dart';

/// A stretch of the take kept in the video, in camera-clock seconds.
class TakeClip {
  const TakeClip(this.start, this.end);

  final double start;
  final double end;

  double get duration => end - start;

  Map<String, dynamic> toJson() => {'start': start, 'end': end};

  factory TakeClip.fromJson(Map<String, dynamic> j) =>
      TakeClip((j['start'] as num).toDouble(), (j['end'] as num).toDouble());

  @override
  bool operator ==(Object other) => other is TakeClip && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'TakeClip(${start.toStringAsFixed(3)}-${end.toStringAsFixed(3)})';
}

/// How far a picture is zoomed in its window: [scale] times its filled or fitted size, with the
/// picture point ([cx], [cy]) (normalized, origin top-left) at the window's centre. See
/// zoom_math.dart for how it sits in a window.
class ZoomValue {
  const ZoomValue({this.scale = 1, this.cx = 0.5, this.cy = 0.5});

  static const none = ZoomValue();
  static const double maxScale = 5;

  final double scale;
  final double cx;
  final double cy;

  /// The picture as it is, neither magnified nor moved.
  bool get isNone => scale <= 1.0001 && (cx - 0.5).abs() < 1e-4 && (cy - 0.5).abs() < 1e-4;

  /// Keeps the scale between 1 and [maxScale] and the centre on the picture (the export does the
  /// same). Where the centre may go also depends on the window: see zoomInWindow.
  ZoomValue clamped() => ZoomValue(
    scale: scale.clamp(1.0, maxScale).toDouble(),
    cx: cx.clamp(0.0, 1.0).toDouble(),
    cy: cy.clamp(0.0, 1.0).toDouble(),
  );

  Map<String, dynamic> toJson() => {'scale': scale, 'cx': cx, 'cy': cy};

  factory ZoomValue.fromJson(Map<String, dynamic> j) => ZoomValue(
    scale: (j['scale'] as num?)?.toDouble() ?? 1,
    cx: (j['cx'] as num?)?.toDouble() ?? 0.5,
    cy: (j['cy'] as num?)?.toDouble() ?? 0.5,
  );

  @override
  bool operator ==(Object other) =>
      other is ZoomValue && other.scale == scale && other.cx == cx && other.cy == cy;

  @override
  int get hashCode => Object.hash(scale, cx, cy);

  @override
  String toString() =>
      'ZoomValue(${scale.toStringAsFixed(2)}x @ ${cx.toStringAsFixed(2)},${cy.toStringAsFixed(2)})';
}

/// A zoom keyframe at take time [t].
class ZoomKey {
  const ZoomKey(this.t, this.value);

  final double t;
  final ZoomValue value;

  Map<String, dynamic> toJson() => {'t': t, ...value.toJson()};

  factory ZoomKey.fromJson(Map<String, dynamic> j) =>
      ZoomKey((j['t'] as num).toDouble(), ZoomValue.fromJson(j));

  @override
  bool operator ==(Object other) => other is ZoomKey && other.t == t && other.value == value;

  @override
  int get hashCode => Object.hash(t, value);
}

/// A picture's zoom over the take. No keys: the whole picture. One key: that zoom throughout.
/// More: it moves between them, easing in and out (the export does the same).
class ZoomTrack {
  const ZoomTrack([this.keys = const []]);

  /// Sorted by time.
  final List<ZoomKey> keys;

  /// Two keys closer than this count as the same moment.
  static const double sameMoment = 0.05;

  bool get isEmpty => keys.isEmpty;
  bool get animated => keys.length > 1;

  ZoomValue valueAt(double t) {
    if (keys.isEmpty) return ZoomValue.none;
    final first = keys.first;
    final last = keys.last;
    if (keys.length == 1 || t <= first.t) return first.value.clamped();
    if (t >= last.t) return last.value.clamped();
    for (var i = 1; i < keys.length; i++) {
      if (t < keys[i].t) {
        final a = keys[i - 1];
        final b = keys[i];
        final span = b.t - a.t;
        final u = span > 0 ? (t - a.t) / span : 1.0;
        final e = u * u * (3 - 2 * u);
        double mix(double x, double y) => x + (y - x) * e;
        return ZoomValue(
          scale: mix(a.value.scale, b.value.scale),
          cx: mix(a.value.cx, b.value.cx),
          cy: mix(a.value.cy, b.value.cy),
        ).clamped();
      }
    }
    return last.value.clamped();
  }

  /// Index of the key at [t], if there is one.
  int? keyAt(double t) {
    for (var i = 0; i < keys.length; i++) {
      if ((keys[i].t - t).abs() <= sameMoment) return i;
    }
    return null;
  }

  /// Sets the zoom at [t]. Without animation the whole take gets it; with animation it
  /// changes the key at [t], or adds one there.
  ZoomTrack withValue(double t, ZoomValue value) {
    final v = value.clamped();
    if (!animated) return ZoomTrack([ZoomKey(keys.isEmpty ? t : keys.first.t, v)]);
    final i = keyAt(t);
    if (i != null) return ZoomTrack([...keys]..[i] = ZoomKey(keys[i].t, v));
    return ZoomTrack(([...keys, ZoomKey(t, v)])..sort((a, b) => a.t.compareTo(b.t)));
  }

  /// Adds a key at [t] holding the current zoom there (no change if one is there already).
  ZoomTrack withKeyAt(double t) {
    if (keyAt(t) != null) return this;
    return ZoomTrack(([...keys, ZoomKey(t, valueAt(t))])..sort((a, b) => a.t.compareTo(b.t)));
  }

  ZoomTrack withoutKeyAt(double t) {
    final i = keyAt(t);
    if (i == null) return this;
    return ZoomTrack([...keys]..removeAt(i));
  }

  List<Map<String, dynamic>> toJson() => [for (final k in keys) k.toJson()];

  factory ZoomTrack.fromJson(List<dynamic>? j) => ZoomTrack(
    [for (final k in j ?? const []) ZoomKey.fromJson(k as Map<String, dynamic>)]
      ..sort((a, b) => a.t.compareTo(b.t)),
  );

  @override
  bool operator ==(Object other) {
    if (other is! ZoomTrack || other.keys.length != keys.length) return false;
    for (var i = 0; i < keys.length; i++) {
      if (other.keys[i] != keys[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(keys);
}

enum BackgroundKind { blur, color }

/// What shows where no window covers the frame, and around a fitted picture.
class BackgroundStyle {
  const BackgroundStyle({this.kind = BackgroundKind.blur, this.color = 0xFF000000});

  static const blurred = BackgroundStyle();

  final BackgroundKind kind;

  /// 0xAARRGGBB; alpha is ignored.
  final int color;

  double get red => ((color >> 16) & 0xFF) / 255;
  double get green => ((color >> 8) & 0xFF) / 255;
  double get blue => (color & 0xFF) / 255;

  Map<String, dynamic> toJson() => {'kind': kind.name, 'color': color};

  factory BackgroundStyle.fromJson(Map<String, dynamic>? j) => j == null
      ? blurred
      : BackgroundStyle(
          kind: BackgroundKind.values.firstWhere(
            (k) => k.name == j['kind'],
            orElse: () => BackgroundKind.blur,
          ),
          color: (j['color'] as num?)?.toInt() ?? 0xFF000000,
        );

  @override
  bool operator ==(Object other) =>
      other is BackgroundStyle && other.kind == kind && other.color == color;

  @override
  int get hashCode => Object.hash(kind, color);
}

/// Edits made after recording that apply to every output shape: what's cut, the zooms,
/// background, overlays, captions and colour. An empty edit leaves the take as recorded.
class TakeEdit {
  const TakeEdit({
    this.clips = const [],
    this.sourceZoom = const ZoomTrack(),
    this.cameraZoom = const ZoomTrack(),
    this.background = BackgroundStyle.blurred,
    this.overlays = const [],
    this.captions = const Captions(),
    this.sourceAdjust = Adjust.none,
    this.cameraAdjust = Adjust.none,
    this.cameraCutout = false,
    this.sourceTiming,
    this.audio = const [],
    this.stems,
    this.whistles,
    this.cleanVoiceFile,
    this.cleanVoice = false,
    this.effects = const [],
    this.transition = CutTransition.none,
    this.transitionDuration = 0.3,
    this.cover,
  });

  /// The cover frame and title, once picked.
  final CoverSettings? cover;

  /// Effects over the whole frame (take clock).
  final List<EffectItem> effects;

  /// How the picture moves across every cut, and for how long (seconds, centred on the cut).
  final CutTransition transition;
  final double transitionDuration;

  /// Sounds added over the take.
  final List<AudioItem> audio;

  /// Your voice with the background noise taken out (relative path), once made.
  final String? cleanVoiceFile;

  /// Separated source audio. The original video is always preserved.
  final SourceStems? stems;
  final WhistleTrack? whistles;

  /// Use [cleanVoiceFile] instead of the camera's own sound.
  final bool cleanVoice;

  /// The camera sound to use: the cleaned-up voice when it's on and made.
  String? get voiceFile => cleanVoice ? cleanVoiceFile : whistles?.enhanced;

  /// When the video plays and holds, if you changed it (take clock, before the sync offset).
  /// Null: as recorded.
  final List<Segment>? sourceTiming;

  /// Kept stretches, in order. Empty keeps the whole take.
  final List<TakeClip> clips;
  final ZoomTrack sourceZoom;
  final ZoomTrack cameraZoom;
  final BackgroundStyle background;

  /// Drawn over the windows in order (later ones on top).
  final List<OverlayItem> overlays;
  final Captions captions;
  final Adjust sourceAdjust;
  final Adjust cameraAdjust;

  /// Cut you out of the camera picture so what's behind shows.
  final bool cameraCutout;

  TakeEdit copyWith({
    List<TakeClip>? clips,
    ZoomTrack? sourceZoom,
    ZoomTrack? cameraZoom,
    BackgroundStyle? background,
    List<OverlayItem>? overlays,
    Captions? captions,
    Adjust? sourceAdjust,
    Adjust? cameraAdjust,
    bool? cameraCutout,
    List<AudioItem>? audio,
    SourceStems? stems,
    WhistleTrack? whistles,
    bool clearStems = false,
    bool? cleanVoice,
    List<EffectItem>? effects,
    CutTransition? transition,
    double? transitionDuration,
  }) => TakeEdit(
    clips: clips ?? this.clips,
    sourceZoom: sourceZoom ?? this.sourceZoom,
    cameraZoom: cameraZoom ?? this.cameraZoom,
    background: background ?? this.background,
    overlays: overlays ?? this.overlays,
    captions: captions ?? this.captions,
    sourceAdjust: sourceAdjust ?? this.sourceAdjust,
    cameraAdjust: cameraAdjust ?? this.cameraAdjust,
    cameraCutout: cameraCutout ?? this.cameraCutout,
    sourceTiming: sourceTiming,
    audio: audio ?? this.audio,
    stems: clearStems ? null : stems ?? this.stems,
    whistles: whistles ?? this.whistles,
    cleanVoiceFile: cleanVoiceFile,
    cleanVoice: cleanVoice ?? this.cleanVoice,
    effects: effects ?? this.effects,
    transition: transition ?? this.transition,
    transitionDuration: transitionDuration ?? this.transitionDuration,
    cover: cover,
  );

  /// The same edit with the video's timing changed; null goes back to the recording.
  TakeEdit withSourceTiming(List<Segment>? timing) => _with(sourceTiming: () => timing);

  /// The same edit with a cleaned-up voice file (null: none) switched on or off.
  TakeEdit withCleanVoice(String? file, {required bool on}) =>
      _with(cleanVoiceFile: () => file, cleanVoice: on && file != null);

  /// The same edit with a new cover (null: none).
  TakeEdit withCover(CoverSettings? cover) => _with(cover: () => cover);

  TakeEdit _with({
    List<Segment>? Function()? sourceTiming,
    String? Function()? cleanVoiceFile,
    bool? cleanVoice,
    CoverSettings? Function()? cover,
  }) =>
      TakeEdit(
        clips: clips,
        sourceZoom: sourceZoom,
        cameraZoom: cameraZoom,
        background: background,
        overlays: overlays,
        captions: captions,
        sourceAdjust: sourceAdjust,
        cameraAdjust: cameraAdjust,
        cameraCutout: cameraCutout,
        sourceTiming: sourceTiming == null ? this.sourceTiming : sourceTiming(),
        audio: audio,
        stems: stems,
        whistles: whistles,
        cleanVoiceFile: cleanVoiceFile == null ? this.cleanVoiceFile : cleanVoiceFile(),
        cleanVoice: cleanVoice ?? this.cleanVoice,
        effects: effects,
        transition: transition,
        transitionDuration: transitionDuration,
        cover: cover == null ? this.cover : cover(),
      );

  /// The effect with [id], or null.
  EffectItem? effect(String? id) {
    for (final e in effects) {
      if (e.id == id) return e;
    }
    return null;
  }

  /// Replaces the effect with the same id.
  TakeEdit withEffect(EffectItem item) => copyWith(effects: [for (final e in effects) e.id == item.id ? item : e]);

  /// The added sound with [id], or null.
  AudioItem? sound(String? id) {
    for (final a in audio) {
      if (a.id == id) return a;
    }
    return null;
  }

  /// Replaces the added sound with the same id.
  TakeEdit withSound(AudioItem item) => copyWith(audio: [for (final a in audio) a.id == item.id ? item : a]);

  /// The overlay with [id], or null.
  OverlayItem? overlay(String? id) {
    for (final o in overlays) {
      if (o.id == id) return o;
    }
    return null;
  }

  /// Replaces the overlay with the same id.
  TakeEdit withOverlay(OverlayItem item) =>
      copyWith(overlays: [for (final o in overlays) o.id == item.id ? item : o]);

  Map<String, dynamic> toJson() => {
    'clips': [for (final c in clips) c.toJson()],
    'sourceZoom': sourceZoom.toJson(),
    'cameraZoom': cameraZoom.toJson(),
    'background': background.toJson(),
    'overlays': [for (final o in overlays) o.toJson()],
    'captions': captions.toJson(),
    'sourceAdjust': sourceAdjust.toJson(),
    'cameraAdjust': cameraAdjust.toJson(),
    'cameraCutout': cameraCutout,
    if (sourceTiming != null) 'sourceTiming': [for (final s in sourceTiming!) s.toJson()],
    if (audio.isNotEmpty) 'audio': [for (final a in audio) a.toJson()],
    if (stems != null) 'stems': stems!.toJson(),
    if (whistles != null) 'whistles': whistles!.toJson(),
    if (cleanVoiceFile != null) 'cleanVoiceFile': cleanVoiceFile,
    if (cleanVoice) 'cleanVoice': cleanVoice,
    if (effects.isNotEmpty) 'effects': [for (final e in effects) e.toJson()],
    if (transition != CutTransition.none) 'transition': transition.name,
    if (transitionDuration != 0.3) 'transitionDuration': transitionDuration,
    if (cover != null) 'cover': cover!.toJson(),
  };

  factory TakeEdit.fromJson(Map<String, dynamic>? j) => j == null
      ? const TakeEdit()
      : TakeEdit(
          clips: [for (final c in j['clips'] as List? ?? const []) TakeClip.fromJson(c as Map<String, dynamic>)],
          sourceZoom: ZoomTrack.fromJson(j['sourceZoom'] as List?),
          cameraZoom: ZoomTrack.fromJson(j['cameraZoom'] as List?),
          background: BackgroundStyle.fromJson(j['background'] as Map<String, dynamic>?),
          overlays: [
            for (final o in j['overlays'] as List? ?? const []) OverlayItem.fromJson(o as Map<String, dynamic>),
          ],
          captions: Captions.fromJson(j['captions'] as Map<String, dynamic>?),
          sourceAdjust: Adjust.fromJson(j['sourceAdjust'] as Map<String, dynamic>?),
          cameraAdjust: Adjust.fromJson(j['cameraAdjust'] as Map<String, dynamic>?),
          cameraCutout: j['cameraCutout'] as bool? ?? false,
          sourceTiming: (j['sourceTiming'] as List?)
              ?.map((s) => Segment.fromJson(s as Map<String, dynamic>))
              .toList(),
          audio: [for (final a in j['audio'] as List? ?? const []) AudioItem.fromJson(a as Map<String, dynamic>)],
          stems: SourceStems.fromJson(j['stems']),
          whistles: WhistleTrack.fromJson(j['whistles']),
          cleanVoiceFile: j['cleanVoiceFile'] as String?,
          cleanVoice: j['cleanVoice'] as bool? ?? false,
          effects: [for (final e in j['effects'] as List? ?? const []) EffectItem.fromJson(e as Map<String, dynamic>)],
          transition: CutTransition.values.firstWhere((t) => t.name == j['transition'], orElse: () => CutTransition.none),
          transitionDuration: (j['transitionDuration'] as num?)?.toDouble() ?? 0.3,
          cover: j['cover'] == null ? null : CoverSettings.fromJson(j['cover'] as Map<String, dynamic>),
        );

  @override
  bool operator ==(Object other) {
    if (other is! TakeEdit ||
        other.sourceZoom != sourceZoom ||
        other.cameraZoom != cameraZoom ||
        other.background != background ||
        other.captions != captions ||
        other.sourceAdjust != sourceAdjust ||
        other.cameraAdjust != cameraAdjust ||
        other.cameraCutout != cameraCutout ||
        other.stems != stems ||
        other.whistles != whistles ||
        other.cleanVoiceFile != cleanVoiceFile ||
        other.cleanVoice != cleanVoice ||
        other.transition != transition ||
        other.transitionDuration != transitionDuration ||
        other.cover != cover ||
        other.effects.length != effects.length ||
        !_sameTiming(other.sourceTiming, sourceTiming) ||
        other.clips.length != clips.length ||
        other.overlays.length != overlays.length ||
        other.audio.length != audio.length) {
      return false;
    }
    for (var i = 0; i < audio.length; i++) {
      if (other.audio[i] != audio[i]) return false;
    }
    for (var i = 0; i < effects.length; i++) {
      if (other.effects[i] != effects[i]) return false;
    }
    for (var i = 0; i < clips.length; i++) {
      if (other.clips[i] != clips[i]) return false;
    }
    for (var i = 0; i < overlays.length; i++) {
      if (other.overlays[i] != overlays[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    Object.hashAll(clips),
    sourceZoom,
    cameraZoom,
    background,
    Object.hashAll(overlays),
    captions,
    sourceAdjust,
    cameraAdjust,
    cameraCutout,
    sourceTiming == null ? null : Object.hashAll(sourceTiming!),
    Object.hashAll(audio),
    stems,
    whistles,
    cleanVoiceFile,
    cleanVoice,
    Object.hashAll(effects),
    transition,
    transitionDuration,
    cover,
  );

  static bool _sameTiming(List<Segment>? a, List<Segment>? b) {
    if (a == null || b == null) return a == b;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}

/// Shortest clip a split or trim may leave, in seconds.
const double kMinClip = 0.2;

/// The clips that play: inside the take, in order and not overlapping. No clips means the
/// whole take. Matches the export engine.
List<TakeClip> effectiveClips(List<TakeClip> clips, double takeDuration) {
  final sorted = [...clips]..sort((a, b) => a.start.compareTo(b.start));
  final out = <TakeClip>[];
  for (final c in sorted) {
    final start = math.max(math.max(c.start, out.isEmpty ? 0.0 : out.last.end), 0.0);
    final end = math.min(c.end, takeDuration);
    if (end - start >= 0.001) out.add(TakeClip(start, end));
  }
  return out.isEmpty ? [TakeClip(0, math.max(0, takeDuration))] : out;
}

/// Length of the finished video.
double outputDuration(List<TakeClip> clips) => clips.fold(0.0, (sum, c) => sum + c.duration);

/// Where each clip starts in the finished video.
List<double> clipOutputStarts(List<TakeClip> clips) {
  final starts = <double>[];
  var at = 0.0;
  for (final c in clips) {
    starts.add(at);
    at += c.duration;
  }
  return starts;
}

/// Take time shown at output time [o].
double outputToTake(List<TakeClip> clips, double o) {
  if (clips.isEmpty) return o;
  var at = 0.0;
  for (final c in clips) {
    if (o < at + c.duration) return c.start + math.max(0, o - at);
    at += c.duration;
  }
  return clips.last.end;
}

/// Output time of take time [t]. A time that was cut maps to where the next clip starts.
double takeToOutput(List<TakeClip> clips, double t) {
  var at = 0.0;
  for (final c in clips) {
    if (t < c.start) return at;
    if (t <= c.end) return at + (t - c.start);
    at += c.duration;
  }
  return at;
}

/// Index of the clip playing at output time [o].
int clipIndexAt(List<TakeClip> clips, double o) {
  var at = 0.0;
  for (var i = 0; i < clips.length; i++) {
    at += clips[i].duration;
    if (o < at) return i;
  }
  return clips.length - 1;
}

/// Splits the clip that holds take time [t]. Unchanged when either piece would be too short.
List<TakeClip> splitAt(List<TakeClip> clips, double t) {
  for (var i = 0; i < clips.length; i++) {
    final c = clips[i];
    if (t > c.start && t < c.end) {
      if (t - c.start < kMinClip || c.end - t < kMinClip) return clips;
      return [...clips.sublist(0, i), TakeClip(c.start, t), TakeClip(t, c.end), ...clips.sublist(i + 1)];
    }
  }
  return clips;
}

/// Removes clip [index], keeping at least one.
List<TakeClip> removeClip(List<TakeClip> clips, int index) {
  if (clips.length <= 1 || index < 0 || index >= clips.length) return clips;
  return [...clips]..removeAt(index);
}

/// Moves the start of clip [index] to take time [start], within what's free before it.
List<TakeClip> trimStart(List<TakeClip> clips, int index, double start) {
  final c = clips[index];
  final earliest = index == 0 ? 0.0 : clips[index - 1].end;
  final s = start.clamp(earliest, math.max(earliest, c.end - kMinClip)).toDouble();
  return [...clips]..[index] = TakeClip(s, c.end);
}

/// Moves the end of clip [index] to take time [end], within what's free after it.
List<TakeClip> trimEnd(List<TakeClip> clips, int index, double end, double takeDuration) {
  final c = clips[index];
  final latest = index == clips.length - 1 ? takeDuration : clips[index + 1].start;
  final e = end.clamp(math.min(c.start + kMinClip, latest), latest).toDouble();
  return [...clips]..[index] = TakeClip(c.start, e);
}
