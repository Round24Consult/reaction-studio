# screen_mirror

The iPhone side of RV24's screen mirroring. The Mac helper in [`mirror/`](../../mirror) captures
the screen and sends H.264 frames over the USB cable (through usbmuxd) or Wi-Fi (Bonjour
`_rv24mirror._tcp`, port 47024). This plugin listens for it, shows the screen in a Flutter
`Texture` and records it to an MP4 without re-encoding.

- `MirrorWire.swift`: the wire format, shared with the Mac helper.
- `MirrorReceiver.swift`, `MirrorMedia.swift`: listening, decoding and recording. Platform-neutral,
  so `mirror/test_harness` runs them on macOS.
- `ScreenMirrorPlugin.swift`: the Flutter glue (Pigeon API in `pigeons/mirror_api.dart`).
