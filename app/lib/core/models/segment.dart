/// A stretch of the camera timeline (seconds). In a play segment the source runs from
/// [sourceStart] at [speed] (2 = twice as fast); in a freeze segment it holds the frame at
/// [sourceStart] with no sound.
class Segment {
  const Segment(this.camStart, this.camEnd, this.sourceStart, {required this.freeze, this.speed = 1});

  final double camStart;
  final double camEnd;
  final double sourceStart;
  final bool freeze;
  final double speed;

  double get duration => camEnd - camStart;

  /// Source seconds this segment uses (none while frozen).
  double get sourceLength => freeze ? 0 : duration * speed;

  /// Where the source is at the end of this segment.
  double get sourceEnd => sourceStart + sourceLength;

  Segment copyWith({double? camStart, double? camEnd, double? sourceStart, bool? freeze, double? speed}) =>
      Segment(
        camStart ?? this.camStart,
        camEnd ?? this.camEnd,
        sourceStart ?? this.sourceStart,
        freeze: freeze ?? this.freeze,
        speed: speed ?? this.speed,
      );

  Map<String, dynamic> toJson() => {
    'camStart': camStart,
    'camEnd': camEnd,
    'sourceStart': sourceStart,
    'freeze': freeze,
    if (speed != 1) 'speed': speed,
  };

  factory Segment.fromJson(Map<String, dynamic> j) => Segment(
    (j['camStart'] as num).toDouble(),
    (j['camEnd'] as num).toDouble(),
    (j['sourceStart'] as num).toDouble(),
    freeze: j['freeze'] as bool? ?? false,
    speed: (j['speed'] as num?)?.toDouble() ?? 1,
  );

  @override
  bool operator ==(Object other) =>
      other is Segment &&
      (other.camStart - camStart).abs() < 1e-6 &&
      (other.camEnd - camEnd).abs() < 1e-6 &&
      (other.sourceStart - sourceStart).abs() < 1e-6 &&
      other.freeze == freeze &&
      (other.speed - speed).abs() < 1e-6;

  @override
  int get hashCode => Object.hash(camStart.toStringAsFixed(4), camEnd.toStringAsFixed(4), freeze);

  @override
  String toString() =>
      '${freeze ? 'Freeze' : 'Play'}(${camStart.toStringAsFixed(3)}-${camEnd.toStringAsFixed(3)} @ ${sourceStart.toStringAsFixed(3)}${speed != 1 ? ' x$speed' : ''})';
}
