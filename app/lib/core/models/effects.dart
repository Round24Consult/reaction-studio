/// Effects drawn over the whole frame.
enum EffectKind {
  flash('Flash', 0.4),
  shake('Shake', 0.8),
  zoomPunch('Zoom punch', 0.6),
  glitch('Glitch', 0.6),
  blur('Blur', 1.0),
  mono('Black & white', 2.0),
  vignette('Vignette', 3.0),
  pulse('Pulse', 1.0);

  const EffectKind(this.label, this.defaultLength);

  final String label;

  /// Seconds a new one lasts.
  final double defaultLength;
}

/// An effect from [start] to [end] (take clock, so it stays with its moment when you cut).
class EffectItem {
  const EffectItem({required this.id, required this.kind, required this.start, required this.end, this.intensity = 0.7});

  final String id;
  final EffectKind kind;
  final double start;
  final double end;

  /// 0..1
  final double intensity;

  static const double minLength = 0.1;

  EffectItem copyWith({double? start, double? end, double? intensity, EffectKind? kind}) => EffectItem(
    id: id,
    kind: kind ?? this.kind,
    start: start ?? this.start,
    end: end ?? this.end,
    intensity: intensity ?? this.intensity,
  );

  Map<String, dynamic> toJson() => {'id': id, 'kind': kind.name, 'start': start, 'end': end, 'intensity': intensity};

  factory EffectItem.fromJson(Map<String, dynamic> j) => EffectItem(
    id: j['id'] as String,
    kind: EffectKind.values.firstWhere((k) => k.name == j['kind'], orElse: () => EffectKind.flash),
    start: (j['start'] as num).toDouble(),
    end: (j['end'] as num).toDouble(),
    intensity: (j['intensity'] as num?)?.toDouble() ?? 0.7,
  );

  @override
  bool operator ==(Object other) =>
      other is EffectItem &&
      other.id == id &&
      other.kind == kind &&
      other.start == start &&
      other.end == end &&
      other.intensity == intensity;

  @override
  int get hashCode => Object.hash(id, kind, start, end, intensity);
}

/// How the picture moves across every cut between kept clips.
enum CutTransition {
  none('None'),
  flash('Flash'),
  fadeBlack('Dip to black'),
  zoom('Zoom'),
  blur('Whip blur'),
  glitch('Glitch');

  const CutTransition(this.label);

  final String label;
}

/// A frame on the take clock or a project-relative photo, with an optional title.
class CoverSettings {
  const CoverSettings({
    required this.time,
    this.title = '',
    this.boxed = false,
    this.color = 0xFFFFFF,
    this.cy = 0.22,
    this.size = 0.1,
    this.photoFile,
    this.fill = true,
    this.previewFile,
  });

  final double time;
  final String title;
  final bool boxed;
  final int color;
  final double cy;
  final double size;
  final String? photoFile;
  final bool fill;

  /// A saved thumbnail for the timeline and library. Exports render at full size.
  final String? previewFile;

  CoverSettings copyWith({
    double? time,
    String? title,
    bool? boxed,
    int? color,
    double? cy,
    double? size,
    String? photoFile,
    bool useVideo = false,
    bool? fill,
    String? previewFile,
  }) => CoverSettings(
    time: time ?? this.time,
    title: title ?? this.title,
    boxed: boxed ?? this.boxed,
    color: color ?? this.color,
    cy: cy ?? this.cy,
    size: size ?? this.size,
    photoFile: useVideo ? null : photoFile ?? this.photoFile,
    fill: fill ?? this.fill,
    previewFile: previewFile ?? this.previewFile,
  );

  Map<String, dynamic> toJson() => {
    'time': time,
    'title': title,
    'boxed': boxed,
    'color': color,
    'cy': cy,
    'size': size,
    if (photoFile != null) 'photoFile': photoFile,
    if (!fill) 'fill': false,
    if (previewFile != null) 'previewFile': previewFile,
  };

  factory CoverSettings.fromJson(Map<String, dynamic> j) => CoverSettings(
    time: (j['time'] as num).toDouble(),
    title: j['title'] as String? ?? '',
    boxed: j['boxed'] as bool? ?? false,
    color: (j['color'] as num?)?.toInt() ?? 0xFFFFFF,
    cy: (j['cy'] as num?)?.toDouble() ?? 0.22,
    size: (j['size'] as num?)?.toDouble() ?? 0.1,
    photoFile: j['photoFile'] as String?,
    fill: j['fill'] as bool? ?? true,
    previewFile: j['previewFile'] as String?,
  );

  @override
  bool operator ==(Object other) =>
      other is CoverSettings &&
      other.time == time &&
      other.title == title &&
      other.boxed == boxed &&
      other.color == color &&
      other.cy == cy &&
      other.size == size &&
      other.photoFile == photoFile &&
      other.fill == fill &&
      other.previewFile == previewFile;

  @override
  int get hashCode => Object.hash(
    time,
    title,
    boxed,
    color,
    cy,
    size,
    photoFile,
    fill,
    previewFile,
  );
}
