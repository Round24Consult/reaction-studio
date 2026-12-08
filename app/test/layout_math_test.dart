import 'package:flutter_test/flutter_test.dart';
import 'package:reaction_studio/core/layout_math.dart';
import 'package:reaction_studio/core/models/export_preset.dart';
import 'package:reaction_studio/core/models/layout_spec.dart';

void expectInside(NRect r) {
  expect(r.x, greaterThanOrEqualTo(-1e-9));
  expect(r.y, greaterThanOrEqualTo(-1e-9));
  expect(r.right, lessThanOrEqualTo(1 + 1e-9));
  expect(r.bottom, lessThanOrEqualTo(1 + 1e-9));
  expect(r.w, greaterThan(0));
  expect(r.h, greaterThan(0));
}

void main() {
  const wideSource = 16 / 9;
  const tallSource = 9 / 16;

  test('every layout x every aspect x swap gives valid panes in draw order', () {
    for (final aspect in AspectPreset.values) {
      for (final type in LayoutType.values) {
        for (final swap in [false, true]) {
          for (final src in [wideSource, tallSource]) {
            final spec = LayoutSpec.defaultFor(aspect).copyWith(type: type, swap: swap);
            final panes = computePanes(spec, canvasAspect: aspect.ratio, sourceAspect: src);
            expect(panes, isNotEmpty);
            for (final p in panes) {
              expectInside(p.rect);
            }
            if (type == LayoutType.cameraOnly) {
              expect(panes.single.kind, PaneKind.camera);
            } else {
              expect(panes.map((p) => p.kind).toSet(), {PaneKind.source, PaneKind.camera});
            }
            if (type == LayoutType.pip) {
              expect(panes.last.isBubble, isTrue, reason: 'bubble is drawn last');
              expect(panes.first.rect, const NRect(0, 0, 1, 1));
            }
          }
        }
      }
    }
  });

  test('top/bottom split puts the source on top unless swapped', () {
    const spec = LayoutSpec(type: LayoutType.splitVertical, splitRatio: 0.4);
    final panes = computePanes(spec, canvasAspect: 9 / 16, sourceAspect: wideSource);
    expect(panes[0].kind, PaneKind.source);
    expect(panes[0].rect, const NRect(0, 0, 1, 0.4));
    expect(panes[1].kind, PaneKind.camera);
    expect(panes[1].rect.y, closeTo(0.4, 1e-9));
    expect(panes[1].rect.h, closeTo(0.6, 1e-9));
    final swapped = computePanes(spec.copyWith(swap: true), canvasAspect: 9 / 16, sourceAspect: wideSource);
    expect(swapped[0].kind, PaneKind.camera);
  });

  test('split ratio is clamped to 0.2..0.8', () {
    final low = computePanes(
      const LayoutSpec(type: LayoutType.splitHorizontal, splitRatio: 0.01),
      canvasAspect: 16 / 9,
      sourceAspect: wideSource,
    );
    expect(low[0].rect.w, kMinSplit);
    final high = computePanes(
      const LayoutSpec(type: LayoutType.splitHorizontal, splitRatio: 0.99),
      canvasAspect: 16 / 9,
      sourceAspect: wideSource,
    );
    expect(high[0].rect.w, kMaxSplit);
  });

  test('bubble keeps its content aspect in pixels', () {
    const canvas = 9 / 16;
    // Source in the bubble.
    final r = bubbleRect(
      const LayoutSpec(type: LayoutType.pip, pipWidth: 0.5),
      canvasAspect: canvas,
      sourceAspect: wideSource,
    );
    final pixelAspect = (r.w * 1080) / (r.h * 1920);
    expect(pixelAspect, closeTo(wideSource, 1e-6));
    // Camera in the bubble.
    final c = bubbleRect(
      const LayoutSpec(type: LayoutType.pip, swap: true, pipWidth: 0.3),
      canvasAspect: 16 / 9,
      sourceAspect: wideSource,
    );
    expect((c.w * 1920) / (c.h * 1080), closeTo(kCameraBubbleAspect, 1e-6));
  });

  test('bubble size and position are clamped inside the frame', () {
    for (final aspect in AspectPreset.values) {
      for (final w in [0.0, 0.05, 0.5, 2.0]) {
        for (final pos in [-1.0, 0.5, 3.0]) {
          final r = bubbleRect(
            LayoutSpec(type: LayoutType.pip, pipWidth: w, pipX: pos, pipY: pos, swap: true),
            canvasAspect: aspect.ratio,
            sourceAspect: wideSource,
          );
          expectInside(r);
          expect(r.w, lessThanOrEqualTo(kMaxBubbleSide + 1e-9));
          expect(r.h, lessThanOrEqualTo(kMaxBubbleSide + 1e-9));
        }
      }
    }
  });

  test('pinch scales the bubble around its centre and drag moves it', () {
    const start = LayoutSpec(type: LayoutType.pip, swap: true, pipX: 0.4, pipY: 0.4, pipWidth: 0.2);
    const canvas = 16 / 9;
    final before = bubbleRect(start, canvasAspect: canvas, sourceAspect: wideSource);
    final bigger = transformBubble(start, dx: 0, dy: 0, scale: 1.5, canvasAspect: canvas, sourceAspect: wideSource);
    final after = bubbleRect(bigger, canvasAspect: canvas, sourceAspect: wideSource);
    expect(after.w, closeTo(before.w * 1.5, 1e-9));
    expect(after.x + after.w / 2, closeTo(before.x + before.w / 2, 1e-9));
    expect(after.y + after.h / 2, closeTo(before.y + before.h / 2, 1e-9));

    final moved = transformBubble(start, dx: 0.1, dy: -0.05, scale: 1, canvasAspect: canvas, sourceAspect: wideSource);
    final m = bubbleRect(moved, canvasAspect: canvas, sourceAspect: wideSource);
    expect(m.x, closeTo(before.x + 0.1, 1e-9));
    expect(m.y, closeTo(before.y - 0.05, 1e-9));
  });

  test('dragging far off-frame keeps the bubble inside', () {
    const start = LayoutSpec(type: LayoutType.pip, pipX: 0.3, pipY: 0.3, pipWidth: 0.3);
    final s = transformBubble(start, dx: 5, dy: 5, scale: 1, canvasAspect: 9 / 16, sourceAspect: wideSource);
    expectInside(bubbleRect(s, canvasAspect: 9 / 16, sourceAspect: wideSource));
  });

  test('snap pulls a bubble near an edge to the margin', () {
    const spec = LayoutSpec(type: LayoutType.pip, swap: true, pipX: 0.69, pipY: 0.01, pipWidth: 0.28);
    const canvas = 16 / 9;
    final snapped = snapBubble(spec, canvasAspect: canvas, sourceAspect: wideSource);
    final r = bubbleRect(snapped, canvasAspect: canvas, sourceAspect: wideSource);
    expect(r.right, closeTo(1 - kBubbleMargin, 1e-9));
    expect(r.y, closeTo(kBubbleMargin * canvas, 1e-9));
  });

  test('mirror applies only to the camera, corners only to the bubble', () {
    const spec = LayoutSpec(type: LayoutType.pip, mirrorCamera: true, pipCornerRadius: 0.05);
    final panes = computePanes(spec, canvasAspect: 9 / 16, sourceAspect: wideSource);
    final cam = panes.firstWhere((p) => p.kind == PaneKind.camera);
    final src = panes.firstWhere((p) => p.kind == PaneKind.source);
    expect(cam.mirror, isTrue);
    expect(src.mirror, isFalse);
    expect(src.isBubble, isTrue);
    expect(src.cornerRadius, 0.05);
    expect(cam.cornerRadius, 0);
  });

  test('spacing insets the windows, leaves an even gap and rounds their corners', () {
    const spec = LayoutSpec(type: LayoutType.splitVertical, splitRatio: 0.5, spacing: 0.04);
    final panes = computePanes(spec, canvasAspect: 9 / 16, sourceAspect: wideSource);
    final top = panes[0].rect;
    final bottom = panes[1].rect;
    // Portrait: the shorter side is the width, so the gap is 0.04 of the width.
    const gx = 0.04;
    const gy = 0.04 * 9 / 16;
    expect(top.x, closeTo(gx, 1e-9));
    expect(top.y, closeTo(gy, 1e-9));
    expect(top.w, closeTo(1 - 2 * gx, 1e-9));
    expect(bottom.y - top.bottom, closeTo(gy, 1e-9));
    expect(1 - bottom.bottom, closeTo(gy, 1e-9));
    expect(panes.every((p) => p.cornerRadius == kSpacedCornerRadius), isTrue);

    final pip = computePanes(
      const LayoutSpec(type: LayoutType.pip, spacing: 0.04),
      canvasAspect: 16 / 9,
      sourceAspect: wideSource,
    );
    expect(pip.first.rect.x, closeTo(0.04 * 9 / 16, 1e-9));
    expect(pip.first.rect.y, closeTo(0.04, 1e-9));
    for (final aspect in AspectPreset.values) {
      for (final type in LayoutType.values) {
        final spaced = LayoutSpec(type: type, spacing: LayoutSpec.kMaxSpacing);
        for (final p in computePanes(spaced, canvasAspect: aspect.ratio, sourceAspect: tallSource)) {
          expectInside(p.rect);
        }
      }
    }
  });

  test('no spacing keeps the windows edge to edge with square corners', () {
    final panes = computePanes(
      const LayoutSpec(type: LayoutType.splitHorizontal),
      canvasAspect: 16 / 9,
      sourceAspect: wideSource,
    );
    expect(panes[0].rect, const NRect(0, 0, 0.5, 1));
    expect(panes[1].rect, const NRect(0.5, 0, 0.5, 1));
    expect(panes.every((p) => p.cornerRadius == 0), isTrue);
  });
}
