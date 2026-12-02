# reaction_composer

Local Flutter plugin that renders a reaction video on iOS with AVFoundation and Core Image:
the camera take is the master timeline, the source video is laid out as play and freeze
segments, and every window (pane) is drawn by a custom compositor.

- `ios/reaction_composer/Sources/reaction_composer/ComposerCore.swift`: composition, compositor,
  export, probe, thumbnails. No Flutter or UIKit imports, so it also builds on macOS.
- `ReactionComposerPlugin.swift`: Pigeon host API glue and the recording audio session.
- `pigeons/composer_api.dart`: API definition. Regenerate with
  `dart run pigeon --input pigeons/composer_api.dart`.

Tests: `python3 -I test_harness/run_tests.py` builds the core for macOS, makes fixture clips with
ffmpeg, exports them and checks pixels and audio of the output.
