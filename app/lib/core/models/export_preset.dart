/// Output frame shapes. One take can be exported in each of these.
enum AspectPreset {
  portrait916('9:16', 1080, 1920, 'TikTok, Reels, Shorts, FB Reels'),
  landscape169('16:9', 1920, 1080, 'YouTube, Facebook, X'),
  square11('1:1', 1080, 1080, 'Instagram and Facebook feed'),
  portrait45('4:5', 1080, 1350, 'Instagram feed');

  const AspectPreset(this.label, this.width, this.height, this.platforms);

  final String label;
  final int width;
  final int height;
  final String platforms;

  /// Width / height.
  double get ratio => width / height;

  String get sizeLabel => '$width x $height';

  static AspectPreset closest(double ratio) => values.reduce(
    (a, b) => (ratio - a.ratio).abs() <= (ratio - b.ratio).abs() ? a : b,
  );

  static AspectPreset fromName(String? name) => AspectPreset.values.firstWhere(
    (a) => a.name == name,
    orElse: () => AspectPreset.portrait916,
  );
}
