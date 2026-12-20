import 'package:flutter/foundation.dart';
import 'package:reaction_composer/reaction_composer.dart';

enum WhistlePreset { natural, clear, studio, concert, solo }

/// Times belong to the uncut camera recording. A null track means unscanned.
/// Empty pitch data marks a hand-added interval for ducking only.
class WhistleTrack {
  const WhistleTrack({
    required this.notes,
    this.excluded = const {},
    this.preset = WhistlePreset.natural,
    this.level = 0.5,
    this.enhanced,
  });

  final List<WhistleSpec> notes;
  final Set<int> excluded;
  final WhistlePreset preset;
  final double level;
  final String? enhanced;

  List<WhistleSpec> get active => [
    for (final (i, n) in notes.indexed)
      if (!excluded.contains(i)) n,
  ];
  double get backing => preset == WhistlePreset.solo ? 0 : level;

  DuckSpec? get duck {
    final spans = active;
    if (backing >= 1 || spans.isEmpty) return null;
    return DuckSpec(starts: [for (final n in spans) n.start], ends: [for (final n in spans) n.end], level: backing);
  }

  WhistleTrack withFile(String? file) => WhistleTrack(
    notes: notes,
    excluded: excluded,
    preset: file == null ? WhistlePreset.natural : preset,
    level: level,
    enhanced: file,
  );

  Map<String, dynamic> toJson() => {
    'notes': [
      for (final n in notes) [n.start, n.end, n.hz],
    ],
    'excluded': excluded.toList(),
    'level': level,
    'preset': preset.name,
    if (enhanced != null) 'enhanced': enhanced,
  };

  static WhistleTrack? fromJson(dynamic value) {
    if (value is! Map) return null;
    return WhistleTrack(
      notes: [
        for (final n in value['notes'] as List)
          WhistleSpec(
            start: (n[0] as num).toDouble(),
            end: (n[1] as num).toDouble(),
            hz: [for (final h in n[2] as List) (h as num).toDouble()],
          ),
      ],
      excluded: (value['excluded'] as List).cast<int>().toSet(),
      level: (value['level'] as num).toDouble().clamp(0, 1),
      preset: WhistlePreset.values.byName(value['preset'] as String),
      enhanced: value['enhanced'] as String?,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is WhistleTrack &&
          preset == other.preset &&
          enhanced == other.enhanced &&
          level == other.level &&
          setEquals(excluded, other.excluded) &&
          listEquals(notes, other.notes);

  @override
  int get hashCode => Object.hash(preset, enhanced, level, Object.hashAllUnordered(excluded), Object.hashAll(notes));
}
