import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

/// Shows [child] (natural size [contentSize]) inside the available box, either cropped to
/// fill it or fitted over a blurred, darkened copy of itself. Matches the export compositor.
class FitFillView extends StatelessWidget {
  const FitFillView({
    super.key,
    required this.contentSize,
    required this.fill,
    required this.builder,
    this.mirror = false,
  });

  final Size contentSize;
  final bool fill;
  final bool mirror;
  final WidgetBuilder builder;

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
        Widget content() => SizedBox(
          width: contentSize.width,
          height: contentSize.height,
          child: builder(context),
        );
        Widget result;
        if (fill) {
          result = ClipRect(
            child: FittedBox(fit: BoxFit.cover, clipBehavior: Clip.hardEdge, child: content()),
          );
        } else {
          final sigma = math.max(box.maxWidth, box.maxHeight) * 0.03;
          result = ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                ImageFiltered(
                  imageFilter: ui.ImageFilter.blur(
                    sigmaX: sigma,
                    sigmaY: sigma,
                    tileMode: TileMode.clamp,
                  ),
                  child: ColorFiltered(
                    colorFilter: _darken,
                    child: FittedBox(fit: BoxFit.cover, clipBehavior: Clip.hardEdge, child: content()),
                  ),
                ),
                FittedBox(fit: BoxFit.contain, child: content()),
              ],
            ),
          );
        }
        return mirror ? Transform.flip(flipX: true, child: result) : result;
      },
    );
  }
}
