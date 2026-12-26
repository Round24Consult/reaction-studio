import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'teleprompter_settings.dart';

/// Let one finger scroll the text normally. Once two fingers land, claim
/// both touches before either can start a scroll or drag a handle.
class _Pinch extends ScaleGestureRecognizer {
  @override
  void handleEvent(PointerEvent event) {
    super.handleEvent(event);
    if (event is PointerDownEvent && pointerCount == 2) resolve(GestureDisposition.accepted);
  }
}

/// The grips operate in screen coordinates. Save fractions of the available
/// space so a new aspect ratio or camera layout cannot put the grips offscreen.
class PromptPanel extends StatefulWidget {
  const PromptPanel({
    super.key,
    required this.settings,
    required this.autoHeight,
    required this.reader,
    required this.controls,
    required this.onChanged,
    required this.onBegin,
  });

  final TeleprompterSettings settings;
  final double Function(double width) autoHeight;
  final Widget Function(double height) reader;
  final Widget Function(double width, Widget move, Widget resize) controls;
  final VoidCallback onBegin;
  final ValueChanged<TeleprompterSettings> onChanged;

  @override
  State<PromptPanel> createState() => _PromptPanelState();
}

class _PromptPanelState extends State<PromptPanel> {
  late var _panel = widget.settings;
  late Size _area;
  late Rect _bounds;
  Rect? _start;
  Offset _origin = Offset.zero;

  @override
  void didUpdateWidget(PromptPanel old) {
    super.didUpdateWidget(old);
    if (old.settings != widget.settings && _start == null) _panel = widget.settings;
  }

  double get _minWidth => math.min(_area.width, math.max(176.0, _area.width * .45));
  double get _minHeight => math.min(_area.height, 104.0);

  void _begin(Offset point) {
    widget.onBegin();
    _start = _bounds;
    _origin = point;
  }

  void _update(Rect proposed, {bool moving = false, bool centered = false}) {
    final width = proposed.width.clamp(_minWidth, _area.width);
    final height = proposed.height.clamp(_minHeight, _area.height);
    final x = centered ? proposed.center.dx - width / 2 : proposed.left;
    final y = centered ? proposed.center.dy - height / 2 : proposed.top;
    final dx = _area.width - width;
    final dy = _area.height - height;
    setState(() {
      _panel = widget.settings.copyWith(
        panelWidth: width / _area.width,
        panelHeight: moving ? _panel.panelHeight : height / _area.height,
        panelX: dx > 0 ? x / dx : .5,
        panelY: dy > 0 ? y / dy : 0,
      );
    });
  }

  void _finish() {
    if (_start == null) return;
    _start = null;
    widget.onChanged(_panel);
  }

  Widget _grip({required bool resize}) {
    final label = resize ? 'Resize teleprompter' : 'Move teleprompter';
    return GestureDetector(
      key: resize ? const Key('prompt-resize') : null,
      behavior: HitTestBehavior.opaque,
      dragStartBehavior: DragStartBehavior.down,
      onPanStart: (d) => _begin(d.globalPosition),
      onPanUpdate: (d) {
        final start = _start;
        if (start == null) return;
        final delta = d.globalPosition - _origin;
        if (resize) {
          _update(Rect.fromLTWH(start.left, start.top, start.width + delta.dx, start.height + delta.dy));
        } else {
          _update(start.shift(delta), moving: true);
        }
      },
      onPanCancel: _finish,
      onPanEnd: (_) => _finish(),
      child: Tooltip(
        message: label,
        child: resize
            ? SizedBox(
                width: 44,
                child: Center(
                  child: Transform.flip(
                    flipX: true,
                    child: const Icon(Icons.open_in_full, size: 19, color: Colors.white),
                  ),
                ),
              )
            : Center(
                child: Container(
                  key: const Key('prompt-handle'),
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(color: Colors.white60, borderRadius: BorderRadius.circular(4)),
                ),
              ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _area = constraints.biggest;
        if (_area.isEmpty) return const SizedBox.shrink();
        final width = (_area.width * _panel.panelWidth).clamp(_minWidth, _area.width);
        final bar = math.min(44.0, _area.height * .36);
        final natural = widget.autoHeight(width) + bar + 6;
        final height = (_panel.panelHeight == 0 ? natural : _area.height * _panel.panelHeight).clamp(
          _minHeight,
          _area.height,
        );
        if (height <= bar + 6) return const SizedBox.shrink();
        final x = _panel.panelX * (_area.width - width);
        final y = _panel.panelY * (_area.height - height);
        _bounds = Rect.fromLTWH(x, y, width, height);

        return Stack(
          children: [
            Positioned.fromRect(
              rect: _bounds,
              child: RawGestureDetector(
                gestures: {
                  _Pinch: GestureRecognizerFactoryWithHandlers<_Pinch>(_Pinch.new, (recognizer) {
                    recognizer
                      ..onStart = (d) {
                        if (d.pointerCount >= 2) _begin(d.focalPoint);
                      }
                      ..onUpdate = (d) {
                        final start = _start;
                        if (start == null || d.pointerCount < 2) return;
                        _update(
                          Rect.fromCenter(
                            center: start.center + (d.focalPoint - _origin),
                            width: start.width * d.scale,
                            height: start.height * d.scale,
                          ),
                          centered: true,
                        );
                      }
                      ..onEnd = (_) => _finish();
                  }),
                },
                child: Material(
                  key: const Key('prompt-panel'),
                  color: Colors.black.withValues(alpha: widget.settings.opacity),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: const BorderSide(color: Colors.white24, width: .8),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const SizedBox(height: 6),
                      Expanded(child: widget.reader(height - bar - 6)),
                      SizedBox(height: bar, child: widget.controls(width, _grip(resize: false), _grip(resize: true))),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
