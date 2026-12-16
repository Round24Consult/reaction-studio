import 'dart:math' as math;

import '../../core/models/take_edit.dart';

/// The source picture's zoom over a take, as you pinch and drag it while recording: where the
/// take starts, then each change as a move the export plays at the same moment.
class TakeZoomRecorder {
  ZoomValue _start = ZoomValue.none;
  final List<ZoomKey> _moves = [];

  /// Moves shorter than this are stretched to it, so a quick change still eases.
  static const double shortestMove = 0.25;

  /// Before the take: the zoom it will start at.
  void setStart(ZoomValue zoom) => _start = zoom;

  /// The take begins, at [zoom].
  void begin(ZoomValue zoom) {
    _start = zoom;
    _moves.clear();
  }

  /// A change from [before] to [after] during the take: from take time [from] (null when the
  /// gesture began before the take did) until [now]. A move replaces any that ran past its start.
  void move(ZoomValue before, ZoomValue after, {double? from, required double now}) {
    if (before == after) return;
    final start = math.max(0.0, from ?? 0);
    final end = math.max(now, start + shortestMove);
    _moves
      ..removeWhere((k) => k.t > start)
      ..addAll([ZoomKey(start, before), ZoomKey(end, after)]);
  }

  /// The take's zoom for the editor and export. Times move like the take's other events: by
  /// [shift] seconds, within a file of [fileSec].
  ZoomTrack track({double shift = 0, double? fileSec}) {
    if (_start == ZoomValue.none && _moves.isEmpty) return const ZoomTrack();
    double at(double t) {
      if (t <= 0) return 0;
      final moved = t + shift;
      return fileSec == null ? math.max(0.0, moved) : moved.clamp(0.0, fileSec).toDouble();
    }

    return ZoomTrack(
      [ZoomKey(0, _start), for (final k in _moves) ZoomKey(at(k.t), k.value)]..sort((a, b) => a.t.compareTo(b.t)),
    );
  }
}
