import 'dart:math' as math;

enum OverlayType { text, image, video }

enum TextLook { plain, box, outline }

/// Text, a picture or a video drawn over the frame from [start] to [end] (take clock).
class OverlayItem {
  const OverlayItem({
    required this.id,
    required this.type,
    required this.start,
    required this.end,
    this.cx = 0.5,
    this.cy = 0.5,
    this.size = 0.08,
    this.opacity = 1,
    this.text = '',
    this.textLook = TextLook.outline,
    this.color = 0xFFFFFF,
    this.file = '',
    this.mediaAspect = 1,
  });

  final String id;
  final OverlayType type;
  final double start;
  final double end;

  /// Centre, normalized with the origin top-left.
  final double cx;
  final double cy;

  /// Text: font size as a share of the frame's shorter side. Picture or video: width as a
  /// share of the frame width.
  final double size;
  final double opacity;
  final String text;
  final TextLook textLook;

  /// 0xRRGGBB: the text colour, or the box colour for [TextLook.box].
  final int color;

  /// Picture or video, relative to the documents folder.
  final String file;

  /// Width / height of the picture or video.
  final double mediaAspect;

  static const double minSize = 0.02;
  static const double maxTextSize = 0.3;
  static const double maxMediaSize = 1.2;

  bool get isMedia => type != OverlayType.text;

  bool visibleAt(double t) => t >= start && t < end;

  OverlayItem copyWith({
    double? start,
    double? end,
    double? cx,
    double? cy,
    double? size,
    double? opacity,
    String? text,
    TextLook? textLook,
    int? color,
    String? file,
    double? mediaAspect,
  }) => OverlayItem(
    id: id,
    type: type,
    start: start ?? this.start,
    end: end ?? this.end,
    cx: cx ?? this.cx,
    cy: cy ?? this.cy,
    size: size ?? this.size,
    opacity: opacity ?? this.opacity,
    text: text ?? this.text,
    textLook: textLook ?? this.textLook,
    color: color ?? this.color,
    file: file ?? this.file,
    mediaAspect: mediaAspect ?? this.mediaAspect,
  );

  /// Moved by (dx, dy) and scaled, kept on the frame and within size limits.
  OverlayItem moved({double dx = 0, double dy = 0, double scale = 1}) => copyWith(
    cx: (cx + dx).clamp(0.0, 1.0).toDouble(),
    cy: (cy + dy).clamp(0.0, 1.0).toDouble(),
    size: (size * scale).clamp(minSize, isMedia ? maxMediaSize : maxTextSize).toDouble(),
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type.name,
    'start': start,
    'end': end,
    'cx': cx,
    'cy': cy,
    'size': size,
    'opacity': opacity,
    'text': text,
    'textLook': textLook.name,
    'color': color,
    'file': file,
    'mediaAspect': mediaAspect,
  };

  factory OverlayItem.fromJson(Map<String, dynamic> j) => OverlayItem(
    id: j['id'] as String,
    type: OverlayType.values.firstWhere((t) => t.name == j['type'], orElse: () => OverlayType.text),
    start: (j['start'] as num).toDouble(),
    end: (j['end'] as num).toDouble(),
    cx: (j['cx'] as num?)?.toDouble() ?? 0.5,
    cy: (j['cy'] as num?)?.toDouble() ?? 0.5,
    size: (j['size'] as num?)?.toDouble() ?? 0.08,
    opacity: (j['opacity'] as num?)?.toDouble() ?? 1,
    text: j['text'] as String? ?? '',
    textLook: TextLook.values.firstWhere((t) => t.name == j['textLook'], orElse: () => TextLook.outline),
    color: (j['color'] as num?)?.toInt() ?? 0xFFFFFF,
    file: j['file'] as String? ?? '',
    mediaAspect: (j['mediaAspect'] as num?)?.toDouble() ?? 1,
  );

  @override
  bool operator ==(Object other) =>
      other is OverlayItem &&
      other.id == id &&
      other.type == type &&
      other.start == start &&
      other.end == end &&
      other.cx == cx &&
      other.cy == cy &&
      other.size == size &&
      other.opacity == opacity &&
      other.text == text &&
      other.textLook == textLook &&
      other.color == color &&
      other.file == file &&
      other.mediaAspect == mediaAspect;

  @override
  int get hashCode =>
      Object.hash(id, type, start, end, cx, cy, size, opacity, text, textLook, color, file, mediaAspect);
}

/// Spreads overlapping overlays over rows for the timeline: each gets the first row free at
/// its start. Returns a row per overlay, in the same order.
List<int> overlayRows(List<OverlayItem> items) {
  final order = [for (var i = 0; i < items.length; i++) i]
    ..sort((a, b) => items[a].start.compareTo(items[b].start));
  final rowEnds = <double>[];
  final rows = List<int>.filled(items.length, 0);
  for (final i in order) {
    var row = rowEnds.indexWhere((end) => end <= items[i].start);
    if (row < 0) {
      row = rowEnds.length;
      rowEnds.add(items[i].end);
    } else {
      rowEnds[row] = items[i].end;
    }
    rows[i] = row;
  }
  return rows;
}

class CaptionWord {
  const CaptionWord(this.text, this.start, this.end);

  final String text;
  final double start;
  final double end;

  Map<String, dynamic> toJson() => {'text': text, 'start': start, 'end': end};

  factory CaptionWord.fromJson(Map<String, dynamic> j) =>
      CaptionWord(j['text'] as String, (j['start'] as num).toDouble(), (j['end'] as num).toDouble());

  @override
  bool operator ==(Object other) =>
      other is CaptionWord && other.text == text && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(text, start, end);
}

/// One caption on screen. [words] carry the timing for the highlight style; editing the text
/// keeps the cue but drops the per-word timing.
class CaptionCue {
  const CaptionCue(this.start, this.end, this.text, [this.words = const []]);

  final double start;
  final double end;
  final String text;
  final List<CaptionWord> words;

  /// The cue with new text; the word timing stays only if the text is unchanged.
  CaptionCue withText(String value) =>
      value == text ? this : CaptionCue(start, end, value, const []);

  Map<String, dynamic> toJson() => {
    'start': start,
    'end': end,
    'text': text,
    'words': [for (final w in words) w.toJson()],
  };

  factory CaptionCue.fromJson(Map<String, dynamic> j) => CaptionCue(
    (j['start'] as num).toDouble(),
    (j['end'] as num).toDouble(),
    j['text'] as String,
    [for (final w in j['words'] as List? ?? const []) CaptionWord.fromJson(w as Map<String, dynamic>)],
  );

  @override
  bool operator ==(Object other) {
    if (other is! CaptionCue ||
        other.start != start ||
        other.end != end ||
        other.text != text ||
        other.words.length != words.length) {
      return false;
    }
    for (var i = 0; i < words.length; i++) {
      if (other.words[i] != words[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(start, end, text, Object.hashAll(words));
}

enum CaptionLook { classic, bold, highlight }

/// The take's transcript and how its captions look. Also drives lowering the video while you
/// talk.
class Captions {
  const Captions({
    this.words = const [],
    this.cues = const [],
    this.show = true,
    this.look = CaptionLook.highlight,
    this.cy = 0.78,
    this.size = 0.06,
    this.highlightColor = 0xFFD60A,
    this.duck = false,
    this.duckLevel = 0.3,
  });

  /// What you said, with times on the take clock.
  final List<CaptionWord> words;
  final List<CaptionCue> cues;
  final bool show;
  final CaptionLook look;

  /// Centre, normalized from the top.
  final double cy;

  /// Font size as a share of the frame's shorter side.
  final double size;

  /// 0xRRGGBB.
  final int highlightColor;

  /// Lower the video while you talk.
  final bool duck;

  /// The video's volume while you talk, as a share of its normal volume.
  final double duckLevel;

  bool get hasTranscript => words.isNotEmpty;

  Captions copyWith({
    List<CaptionWord>? words,
    List<CaptionCue>? cues,
    bool? show,
    CaptionLook? look,
    double? cy,
    double? size,
    int? highlightColor,
    bool? duck,
    double? duckLevel,
  }) => Captions(
    words: words ?? this.words,
    cues: cues ?? this.cues,
    show: show ?? this.show,
    look: look ?? this.look,
    cy: cy ?? this.cy,
    size: size ?? this.size,
    highlightColor: highlightColor ?? this.highlightColor,
    duck: duck ?? this.duck,
    duckLevel: duckLevel ?? this.duckLevel,
  );

  Map<String, dynamic> toJson() => {
    'words': [for (final w in words) w.toJson()],
    'cues': [for (final c in cues) c.toJson()],
    'show': show,
    'look': look.name,
    'cy': cy,
    'size': size,
    'highlightColor': highlightColor,
    'duck': duck,
    'duckLevel': duckLevel,
  };

  factory Captions.fromJson(Map<String, dynamic>? j) => j == null
      ? const Captions()
      : Captions(
          words: [for (final w in j['words'] as List? ?? const []) CaptionWord.fromJson(w as Map<String, dynamic>)],
          cues: [for (final c in j['cues'] as List? ?? const []) CaptionCue.fromJson(c as Map<String, dynamic>)],
          show: j['show'] as bool? ?? true,
          look: CaptionLook.values.firstWhere((l) => l.name == j['look'], orElse: () => CaptionLook.highlight),
          cy: (j['cy'] as num?)?.toDouble() ?? 0.78,
          size: (j['size'] as num?)?.toDouble() ?? 0.06,
          highlightColor: (j['highlightColor'] as num?)?.toInt() ?? 0xFFD60A,
          duck: j['duck'] as bool? ?? false,
          duckLevel: (j['duckLevel'] as num?)?.toDouble() ?? 0.3,
        );

  @override
  bool operator ==(Object other) {
    if (other is! Captions ||
        other.show != show ||
        other.look != look ||
        other.cy != cy ||
        other.size != size ||
        other.highlightColor != highlightColor ||
        other.duck != duck ||
        other.duckLevel != duckLevel ||
        other.words.length != words.length ||
        other.cues.length != cues.length) {
      return false;
    }
    for (var i = 0; i < words.length; i++) {
      if (other.words[i] != words[i]) return false;
    }
    for (var i = 0; i < cues.length; i++) {
      if (other.cues[i] != cues[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    Object.hashAll(words),
    Object.hashAll(cues),
    show,
    look,
    cy,
    size,
    highlightColor,
    duck,
    duckLevel,
  );
}

/// Groups words into short captions: a new one starts after a sentence, a pause, or when the
/// line gets long. Each stays up until the next starts (if that's soon) and at least
/// [minShow] seconds.
List<CaptionCue> buildCues(
  List<CaptionWord> words, {
  int maxWords = 5,
  int maxChars = 26,
  double maxGap = 0.7,
  double maxLength = 2.6,
  double minShow = 0.7,
}) {
  final groups = <List<CaptionWord>>[];
  var current = <CaptionWord>[];
  for (final w in words) {
    if (w.text.trim().isEmpty) continue;
    if (current.isNotEmpty) {
      final last = current.last;
      final chars = current.fold<int>(0, (n, x) => n + x.text.length + 1) + w.text.length;
      final sentenceEnded = RegExp(r'[.!?…]$').hasMatch(last.text);
      if (current.length >= maxWords ||
          chars > maxChars ||
          w.start - last.end > maxGap ||
          w.end - current.first.start > maxLength ||
          sentenceEnded) {
        groups.add(current);
        current = <CaptionWord>[];
      }
    }
    current.add(w);
  }
  if (current.isNotEmpty) groups.add(current);

  final cues = <CaptionCue>[];
  for (var i = 0; i < groups.length; i++) {
    final g = groups[i];
    final start = g.first.start;
    final next = i + 1 < groups.length ? groups[i + 1].first.start : double.infinity;
    var end = g.last.end;
    if (next - end < 0.4) end = next;
    end = math.min(math.max(end, start + minShow), next);
    cues.add(CaptionCue(start, end, g.map((w) => w.text).join(' '), g));
  }
  return cues;
}

/// When you're talking: words merged across short pauses, on the take clock.
List<(double, double)> speechIntervals(List<CaptionWord> words, {double mergeGap = 0.6}) {
  final sorted = [...words]..sort((a, b) => a.start.compareTo(b.start));
  final out = <(double, double)>[];
  for (final w in sorted) {
    if (out.isNotEmpty && w.start - out.last.$2 <= mergeGap) {
      out[out.length - 1] = (out.last.$1, math.max(out.last.$2, w.end));
    } else {
      out.add((w.start, w.end));
    }
  }
  return out;
}

/// Colour adjustments for one picture. The defaults change nothing.
class Adjust {
  const Adjust({
    this.brightness = 0,
    this.contrast = 1,
    this.saturation = 1,
    this.warmth = 0,
    this.vibrance = 0,
    this.shadows = 0,
    this.highlights = 0,
    this.sharpen = 0,
    this.smooth = 0,
  });

  static const none = Adjust();

  /// -1..1
  final double brightness;

  /// 0.5..1.5, 1 = unchanged
  final double contrast;

  /// 0..2, 1 = unchanged
  final double saturation;

  /// -1 (cooler) .. 1 (warmer)
  final double warmth;

  /// 0..1: more colour where it's dull.
  final double vibrance;

  /// 0..1: lifts dark areas.
  final double shadows;

  /// 0..1: brings back bright areas.
  final double highlights;

  /// 0..1
  final double sharpen;

  /// 0..1: softer skin (Retouch).
  final double smooth;

  bool get isNone => this == none;

  static const presets = <String, Adjust>{
    'None': none,
    'Vivid': Adjust(contrast: 1.1, saturation: 1.35),
    'Warm': Adjust(warmth: 0.5, saturation: 1.1),
    'Cool': Adjust(warmth: -0.5),
    'Mono': Adjust(saturation: 0, contrast: 1.1),
    'Fade': Adjust(brightness: 0.15, contrast: 0.85, saturation: 0.75),
  };

  Adjust copyWith({
    double? brightness,
    double? contrast,
    double? saturation,
    double? warmth,
    double? vibrance,
    double? shadows,
    double? highlights,
    double? sharpen,
    double? smooth,
  }) => Adjust(
    brightness: brightness ?? this.brightness,
    contrast: contrast ?? this.contrast,
    saturation: saturation ?? this.saturation,
    warmth: warmth ?? this.warmth,
    vibrance: vibrance ?? this.vibrance,
    shadows: shadows ?? this.shadows,
    highlights: highlights ?? this.highlights,
    sharpen: sharpen ?? this.sharpen,
    smooth: smooth ?? this.smooth,
  );

  /// The colour look of [preset] with this one's light and retouch kept.
  Adjust withLook(Adjust preset) =>
      preset.copyWith(vibrance: vibrance, shadows: shadows, highlights: highlights, sharpen: sharpen, smooth: smooth);

  /// Only the colour look (what the presets set).
  Adjust get look => Adjust(brightness: brightness, contrast: contrast, saturation: saturation, warmth: warmth);

  Map<String, dynamic> toJson() => {
    'brightness': brightness,
    'contrast': contrast,
    'saturation': saturation,
    'warmth': warmth,
    if (vibrance != 0) 'vibrance': vibrance,
    if (shadows != 0) 'shadows': shadows,
    if (highlights != 0) 'highlights': highlights,
    if (sharpen != 0) 'sharpen': sharpen,
    if (smooth != 0) 'smooth': smooth,
  };

  factory Adjust.fromJson(Map<String, dynamic>? j) => j == null
      ? none
      : Adjust(
          brightness: (j['brightness'] as num?)?.toDouble() ?? 0,
          contrast: (j['contrast'] as num?)?.toDouble() ?? 1,
          saturation: (j['saturation'] as num?)?.toDouble() ?? 1,
          warmth: (j['warmth'] as num?)?.toDouble() ?? 0,
          vibrance: (j['vibrance'] as num?)?.toDouble() ?? 0,
          shadows: (j['shadows'] as num?)?.toDouble() ?? 0,
          highlights: (j['highlights'] as num?)?.toDouble() ?? 0,
          sharpen: (j['sharpen'] as num?)?.toDouble() ?? 0,
          smooth: (j['smooth'] as num?)?.toDouble() ?? 0,
        );

  @override
  bool operator ==(Object other) =>
      other is Adjust &&
      other.brightness == brightness &&
      other.contrast == contrast &&
      other.saturation == saturation &&
      other.warmth == warmth &&
      other.vibrance == vibrance &&
      other.shadows == shadows &&
      other.highlights == highlights &&
      other.sharpen == sharpen &&
      other.smooth == smooth;

  @override
  int get hashCode =>
      Object.hash(brightness, contrast, saturation, warmth, vibrance, shadows, highlights, sharpen, smooth);
}
