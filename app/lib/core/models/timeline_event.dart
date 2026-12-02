enum TimelineEventType { play, pause, seek }

/// Something the source player did during a take. [t] is seconds on the camera clock,
/// [sourcePos] the source position (seconds) at that moment.
class TimelineEvent {
  const TimelineEvent(this.t, this.type, this.sourcePos);

  final double t;
  final TimelineEventType type;
  final double sourcePos;

  TimelineEvent shifted(double by) => TimelineEvent(t + by, type, sourcePos);

  Map<String, dynamic> toJson() => {'t': t, 'type': type.name, 'pos': sourcePos};

  factory TimelineEvent.fromJson(Map<String, dynamic> j) => TimelineEvent(
    (j['t'] as num).toDouble(),
    TimelineEventType.values.byName(j['type'] as String),
    (j['pos'] as num).toDouble(),
  );

  @override
  bool operator ==(Object other) =>
      other is TimelineEvent &&
      other.t == t &&
      other.type == type &&
      other.sourcePos == sourcePos;

  @override
  int get hashCode => Object.hash(t, type, sourcePos);

  @override
  String toString() => 'TimelineEvent($t, ${type.name}, $sourcePos)';
}
