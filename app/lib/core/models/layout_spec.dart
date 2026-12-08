import 'export_preset.dart';

enum LayoutType {
  /// Only the camera.
  cameraOnly,

  /// Top and bottom.
  splitVertical,

  /// Left and right.
  splitHorizontal,

  /// One window full frame, the other in a movable bubble.
  pip,
}

enum PaneKind { source, camera }

/// Where the two windows go. All positions are normalized to the output frame (0..1,
/// origin top-left), so the same spec drives the on-screen preview and the export.
class LayoutSpec {
  const LayoutSpec({
    this.type = LayoutType.splitVertical,
    this.splitRatio = 0.5,
    this.swap = false,
    this.pipX = 0.62,
    this.pipY = 0.05,
    this.pipWidth = 0.34,
    this.sourceFill = false,
    this.cameraFill = true,
    this.pipCornerRadius = 0.04,
    this.mirrorCamera = false,
    this.spacing = 0,
  });

  final LayoutType type;

  /// Share of the frame for the first window (top or left), 0.2..0.8.
  final double splitRatio;

  /// Splits: false puts the source first (top/left). PiP: false puts the camera full frame
  /// with the source in the bubble; true puts the source full frame with the camera bubble.
  final bool swap;

  final double pipX;
  final double pipY;

  /// Bubble width as a share of the frame width. Its height follows from its content.
  final double pipWidth;

  /// true = crop to fill the window, false = fit inside it over a blurred copy.
  final bool sourceFill;
  final bool cameraFill;

  /// Bubble corner radius as a share of the frame's shorter side.
  final double pipCornerRadius;

  /// Flip the camera picture horizontally in the export and preview.
  final bool mirrorCamera;

  /// Gap around and between the windows, as a share of the frame's shorter side (0 = none,
  /// up to [kMaxSpacing]). With a gap the windows get rounded corners and the background shows.
  final double spacing;

  static const double kMaxSpacing = 0.08;

  /// Sensible starting layout for each output shape.
  static LayoutSpec defaultFor(AspectPreset aspect) {
    switch (aspect) {
      case AspectPreset.portrait916:
        return const LayoutSpec(type: LayoutType.splitVertical, splitRatio: 0.45);
      case AspectPreset.landscape169:
        return const LayoutSpec(
          type: LayoutType.pip,
          swap: true,
          sourceFill: false,
          pipX: 0.70,
          pipY: 0.45,
          pipWidth: 0.27,
        );
      case AspectPreset.square11:
      case AspectPreset.portrait45:
        return const LayoutSpec(type: LayoutType.splitVertical, splitRatio: 0.5);
    }
  }

  LayoutSpec copyWith({
    LayoutType? type,
    double? splitRatio,
    bool? swap,
    double? pipX,
    double? pipY,
    double? pipWidth,
    bool? sourceFill,
    bool? cameraFill,
    double? pipCornerRadius,
    bool? mirrorCamera,
    double? spacing,
  }) => LayoutSpec(
    type: type ?? this.type,
    splitRatio: splitRatio ?? this.splitRatio,
    swap: swap ?? this.swap,
    pipX: pipX ?? this.pipX,
    pipY: pipY ?? this.pipY,
    pipWidth: pipWidth ?? this.pipWidth,
    sourceFill: sourceFill ?? this.sourceFill,
    cameraFill: cameraFill ?? this.cameraFill,
    pipCornerRadius: pipCornerRadius ?? this.pipCornerRadius,
    mirrorCamera: mirrorCamera ?? this.mirrorCamera,
    spacing: spacing ?? this.spacing,
  );

  Map<String, dynamic> toJson() => {
    'type': type.name,
    'splitRatio': splitRatio,
    'swap': swap,
    'pipX': pipX,
    'pipY': pipY,
    'pipWidth': pipWidth,
    'sourceFill': sourceFill,
    'cameraFill': cameraFill,
    'pipCornerRadius': pipCornerRadius,
    'mirrorCamera': mirrorCamera,
    'spacing': spacing,
  };

  factory LayoutSpec.fromJson(Map<String, dynamic> j) => LayoutSpec(
    type: LayoutType.values.firstWhere(
      (t) => t.name == j['type'],
      orElse: () => LayoutType.splitVertical,
    ),
    splitRatio: (j['splitRatio'] as num?)?.toDouble() ?? 0.5,
    swap: j['swap'] as bool? ?? false,
    pipX: (j['pipX'] as num?)?.toDouble() ?? 0.62,
    pipY: (j['pipY'] as num?)?.toDouble() ?? 0.05,
    pipWidth: (j['pipWidth'] as num?)?.toDouble() ?? 0.34,
    sourceFill: j['sourceFill'] as bool? ?? false,
    cameraFill: j['cameraFill'] as bool? ?? true,
    pipCornerRadius: (j['pipCornerRadius'] as num?)?.toDouble() ?? 0.04,
    mirrorCamera: j['mirrorCamera'] as bool? ?? false,
    spacing: (j['spacing'] as num?)?.toDouble() ?? 0,
  );

  @override
  bool operator ==(Object other) =>
      other is LayoutSpec &&
      other.type == type &&
      other.splitRatio == splitRatio &&
      other.swap == swap &&
      other.pipX == pipX &&
      other.pipY == pipY &&
      other.pipWidth == pipWidth &&
      other.sourceFill == sourceFill &&
      other.cameraFill == cameraFill &&
      other.pipCornerRadius == pipCornerRadius &&
      other.mirrorCamera == mirrorCamera &&
      other.spacing == spacing;

  @override
  int get hashCode => Object.hash(
    type,
    splitRatio,
    swap,
    pipX,
    pipY,
    pipWidth,
    sourceFill,
    cameraFill,
    pipCornerRadius,
    mirrorCamera,
    spacing,
  );
}
