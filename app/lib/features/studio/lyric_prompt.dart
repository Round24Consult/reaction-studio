import 'package:flutter/widgets.dart';

/// Shows an existing silent lyric video as a private cue on the camera preview.
/// The studio owns playback so the cue follows its scrubber and pauses.
class LyricPrompt extends StatelessWidget {
  const LyricPrompt({super.key, required this.video, required this.videoSize});

  final Widget video;
  final Size videoSize;

  // LyricRoll paints white on a solid status colour. The brightest background
  // averages 163 per RGB channel. Leave room for compression, then fade the
  // white lettering in from an average of 172 to full opacity at 240.
  static const _whiteText = ColorFilter.matrix(<double>[
    0, 0, 0, 0, 255, //
    0, 0, 0, 0, 255, //
    0, 0, 0, 0, 255, //
    1.25, 1.25, 1.25, 0, -645,
  ]);

  @override
  Widget build(BuildContext context) {
    if (videoSize.isEmpty || !videoSize.isFinite) return const SizedBox.expand();
    return ClipRect(
      child: ColorFiltered(
        colorFilter: _whiteText,
        // The movie's cue is centred. Move it towards the lens to make
        // space for the next two lines, keeping both ends in view.
        child: FractionalTranslation(
          translation: const Offset(0, -.2),
          child: FittedBox(
            fit: BoxFit.fitWidth,
            child: SizedBox.fromSize(size: videoSize, child: video),
          ),
        ),
      ),
    );
  }
}
