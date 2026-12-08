import 'models/export_preset.dart';
import 'models/layout_spec.dart';
import 'models/reaction_project.dart';
import 'models/take_edit.dart';

/// The parts of a project the editor can change, so undo never touches the list of exports.
class EditSnapshot {
  const EditSnapshot({
    required this.aspect,
    required this.layouts,
    required this.edit,
    required this.sourceVolume,
    required this.micVolume,
    required this.syncOffset,
  });

  factory EditSnapshot.of(ReactionProject p) => EditSnapshot(
    aspect: p.aspect,
    layouts: p.layouts,
    edit: p.edit,
    sourceVolume: p.sourceVolume,
    micVolume: p.micVolume,
    syncOffset: p.syncOffset,
  );

  final AspectPreset aspect;
  final Map<AspectPreset, LayoutSpec> layouts;
  final TakeEdit edit;
  final double sourceVolume;
  final double micVolume;
  final double syncOffset;

  ReactionProject applyTo(ReactionProject p) => p.copyWith(
    aspect: aspect,
    layouts: layouts,
    edit: edit,
    sourceVolume: sourceVolume,
    micVolume: micVolume,
    syncOffset: syncOffset,
  );
}

/// Undo and redo over snapshots. Call [record] with the state just before a change.
class UndoStack<T> {
  UndoStack({this.limit = 100});

  final int limit;
  final List<T> _undo = [];
  final List<T> _redo = [];

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  void record(T before) {
    _undo.add(before);
    if (_undo.length > limit) _undo.removeAt(0);
    _redo.clear();
  }

  /// The state to go back to, given the current one; null when there's nothing to undo.
  T? undo(T current) {
    if (_undo.isEmpty) return null;
    _redo.add(current);
    return _undo.removeLast();
  }

  T? redo(T current) {
    if (_redo.isEmpty) return null;
    _undo.add(current);
    return _redo.removeLast();
  }
}
