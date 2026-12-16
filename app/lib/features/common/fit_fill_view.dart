import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../../core/models/take_edit.dart';
import '../../core/zoom_math.dart';

/// Shows [child] (natural size [contentSize]) inside the available box, cropped to fill it or
/// fitted over a blurred, darkened copy of itself, then zoomed by [zoom]. Matches the export
/// compositor (see zoom_math.dart).
class FitFillView extends StatelessWidget {
  const FitFillView({
    super.key,
    required this.contentSize,
    required this.fill,
    required this.builder,
    this.mirror = false,
    this.zoom = ZoomValue.none,
  });

  final Size contentSize;
  final bool fill;
  final bool mirror;
  final WidgetBuilder builder;
  final ZoomValue zoom;

  static const _darken = ColorFilter.matrix(<double>[
    1, 0, 0, 0, -30, //
    0, 1, 0, 0, -30, //
    0, 0, 1, 0, -30, //
    0, 0, 0, 1, 0,
  ]);

  @override
  Widget build(BuildContext context) {
    if (contentSize.isEmpty) return const ColoredBox(color: Colors.black);
    return LayoutBuilder(
      builder: (context, box) {
        final window = box.biggest;
        Widget content() => SizedBox(width: contentSize.width, height: contentSize.height, child: builder(context));
        final placed = placedPicture(window: window, picture: contentSize, fill: fill, zoom: zoom);
        final covers =
            placed.left <= 0.5 &&
            placed.top <= 0.5 &&
            placed.right >= window.width - 0.5 &&
            placed.bottom >= window.height - 0.5;
        final sigma = math.max(window.width, window.height) * 0.03;
        Widget result = ClipRect(
          child: Stack(
            fit: StackFit.expand,
            children: [
              // Where the picture doesn't reach, a blurred copy of it.
              if (!covers)
                ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma, tileMode: TileMode.clamp),
                  child: ColorFiltered(
                    colorFilter: _darken,
                    child: FittedBox(fit: BoxFit.cover, clipBehavior: Clip.hardEdge, child: content()),
                  ),
                ),
              Positioned.fromRect(
                rect: placed,
                child: FittedBox(fit: BoxFit.fill, child: content()),
              ),
            ],
          ),
        );
        if (mirror) result = Transform.flip(flipX: true, child: result);
        return result;
      },
    );
  }
}
