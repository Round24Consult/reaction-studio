# Screen tutorials: mirror your Mac screen

Record split-screen tutorials: your Mac's screen live in the top window, you on the iPhone's
camera below. The phone records the screen together with the take, so you can change the layout,
the sizes and the shape (9:16, 16:9, 1:1, 4:5) afterwards and export it like any other reaction.

## What you need

- A Mac with macOS 14 or later. To build the helper yourself you also need Xcode (or the
  Command Line Tools); otherwise download it (below).
- The iPhone connected by cable, or on the same Wi-Fi as the Mac.

## Start mirroring

1. On the Mac, start **RV24 Mirror**, in either of two ways.

   **Download it:**
   [RV24-Mirror-macOS.zip](https://github.com/Round24Consult/reaction-studio/releases/latest/download/RV24-Mirror-macOS.zip)
   from the [latest release](https://github.com/Round24Consult/reaction-studio/releases/latest),
   for Apple Silicon and Intel Macs. Unzip it, move **RV24 Mirror** to
   Applications and open it. It isn't notarized by Apple, so the first time macOS says it can't
   check it: open **System Settings > Privacy & Security**, click **Open Anyway** next to RV24
   Mirror, and confirm. It runs in the menu bar (a two-rectangle icon), which shows its status
   and has **Quit RV24 Mirror**.

   **Or build it**, in the `reaction-studio` folder:

   ```sh
   make -C mirror mirror
   ```

   This builds **RV24 Mirror** (a small app with no window) and starts it; its status shows in
   the terminal and in the menu bar. Press Ctrl-C to stop it.

   The first time, macOS asks to let RV24 Mirror record the screen. Open **System Settings >
   Privacy & Security > Screen & System Audio Recording**, turn on **RV24 Mirror**, and run the
   command again. Over Wi-Fi, macOS may also ask to let it find devices on your local network.

2. On the iPhone, tap **New reaction > Mirror your computer screen**. The phone finds the Mac (the
   cable first, then Wi-Fi) and asks **Show the screen from "your Mac"?** the first time. Tap
   **Allow**; it remembers the Mac.

3. The screen appears in the top window. Record as usual. **Pause all** pauses the camera; the
   screen keeps being recorded and the export skips the paused part.

### Options

| Command | What it does |
|---|---|
| `make -C mirror mirror WINDOW="Google Chrome"` | Send one window (an app name or part of its title) instead of the whole screen |
| `make -C mirror mirror SCREEN=2` | Send another display |

Sending one window is the easiest way to show only what matters (your editor or browser) at a
readable size. **Fill** in the studio crops the screen to the window instead of fitting it.

## How it works

- RV24 Mirror captures with ScreenCaptureKit (up to 30 fps, at most 1920 pixels on the long side)
  and encodes with the Mac's hardware H.264 encoder (about 8 Mbit/s, a keyframe at least every
  2 seconds and whenever the phone asks).
- Over USB it connects through usbmuxd, the tunnel Xcode and Finder use, to port 47024 on the
  phone. Otherwise it looks for the phone's Bonjour service `_rv24mirror._tcp` on the network.
- The phone shows the frames live and, while you record, writes the same frames into an MP4
  without re-encoding. When the take is saved, that file goes into your library as a "Screen
  recording" and becomes the take's source video.
- The wire format is in `packages/screen_mirror/ios/screen_mirror/Sources/screen_mirror/MirrorWire.swift`,
  shared by both sides. `make -C mirror test` runs the end-to-end test (encoder, loopback
  connection, receiver, recording; needs ffmpeg).

## Troubleshooting

- **The phone keeps waiting.** Check that RV24 Mirror says "Waiting for the iPhone" in the
  terminal and that the mirror screen is open on the phone. Over Wi-Fi, both must be on the same
  network, and the phone must be allowed Local Network access (Settings > Privacy & Security >
  Local Network). A cable avoids the network entirely.
- **"macOS has not allowed RV24 Mirror to record the screen yet."** Turn it on as above. If you
  rebuilt it with ad-hoc signing (no `mirror/Signing.mk`), macOS may ask again after a rebuild.
- **The picture lags a little.** Expect about 0.1 to 0.3 seconds over Wi-Fi and less over USB. In
  the editor's **Audio** tool, **Sync** moves the screen earlier or later against your voice.

## Limits

- The sender runs on macOS only.
- The Mac's sound is not sent; your mic records your voice.
- Zooming into part of the screen in the studio is not there yet; send a single window instead.
