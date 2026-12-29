<div align="center">

<img src="branding/rv24-icon-1024.png" width="128" alt="RV24 app icon">

# Reaction Studio

**Make reaction videos on your iPhone. Free and open source.**

One window plays the video you're reacting to, the other records you on camera.
Export the result for TikTok, Instagram Reels, YouTube Shorts, YouTube, Facebook and X.

[![CI](https://github.com/Round24Consult/reaction-studio/actions/workflows/ci.yml/badge.svg)](https://github.com/Round24Consult/reaction-studio/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
![Platform: iOS](https://img.shields.io/badge/platform-iOS-black)

<img src="docs/screenshots/hero.png" alt="Reaction Studio screens: library, export editor and downloader" width="900">

</div>

## What it does

- **Edit an existing video.** Tap **Edit video** and choose Photos, Files or a video from
  your library. The editor keeps a separate copy, fits the whole frame and uses one audio
  track. Trim, add captions or a cover, then export to save, share or post through a connected account.
- **Record a phone tutorial.** Tap **Phone tutorial → Record screen** on iOS 27 or later
  with a supported device and SDK. Hide notifications and passwords first. Choose the mic
  in the iOS picker and wait for the recording indicator before switching apps. Stop from
  iOS or return to the app and tap **Stop recording**. Reopen **Phone tutorial** to pick up
  a pending take. Tap **Edit recording** to trim off the app switch and check for private details.
  Some apps restrict capture. App sound and optional narration are mixed into one track.
- **Add your face if you want.** Enable **Add face camera after recording** before opening
  the take or importing a screen recording. Use headphones, tap Record, and narrate as the
  screen replays. Drag the camera bubble away from your demo. The screen clip stays in the
  library for another attempt. Full-display recording does not include live face capture.
  Older iPhones can record from Control Center, then import through Photos. You can also
  transfer a recording from another device and choose Files.

- **Record while you watch.** The video plays in one window while the front (or back) camera
  records you in the other, with a 3-2-1 countdown.
- **Read a script to camera.** On iPhone, choose **New reaction → Camera only → Add script**.
  Paste your text, set the type, pace and countdown, then tap **Done**. Tap the words to
  rehearse or pause. Double-tap a word to edit it, or tap the pencil for settings.
  Editing during a take pauses recording until you tap **Resume**. Pinch or drag the
  bottom-right corner to resize the panel. Drag the centre handle to move it. The app
  remembers the position and size. **Reset panel** restores the default. Use the eye
  button to check your framing. **Start line** sets where the first line appears when
  you rewind or record. Move it right to start lower and give yourself more reading time.
  Only the camera and microphone go into the video. You can add captions and graphics in the editor.
  **Follow my voice** uses on-device speech recognition during recording when available.
  If recognition stops, the script continues at the chosen speed. Drag the text and tap
  to resume if you skip ahead.
- **Read over iPhone Camera.** Choose **New reaction → Floating script**, set your
  pace, **Start line** and countdown, then tap **Float**. You can also tap **Float**
  beside **Edit script** in Camera only before recording. Switch to Camera, select
  **Video** and tap the floating window to reveal **Play**. The countdown starts
  when you press Play. Start recording separately in Camera. Drag the window to
  move it or pinch to resize. iOS controls the available sizes and positions.
  The window uses timed scrolling so Camera has the microphone. Close it to edit
  the script in Reaction Studio.
- **Scroll lyrics while you perform.** Choose **New reaction → Write something → Scroll lyrics**.
  Paste up to 12,000 characters, tap Play and adjust the text size and total duration.
  **Auto** estimates 2.5 seconds per displayed line. Choose **Use scrolling lyrics** to save
  a silent video and open the camera. Tap the words to pause and resume. Select **Camera only**
  to float those words over your preview for private reading. The split and bubble layouts
  include the lyrics in the export. Leave **Scroll lyrics** off for a static status.
- **Four layouts.** Choose camera only, left and right, top and bottom, or a
  picture-in-picture bubble. Camera only starts with the source sound muted. For reactions
  you can still change the mix and layout in the editor.
- **Resize anything.** Drag the divider between the windows; drag and pinch the bubble to move and
  resize it. It snaps to the edges.
- **Frame the video or photo.** Pinch and drag inside its window to zoom and move it, before or while
  you record. A fitted picture grows past its blurred bands; a change during the take becomes a
  smooth move in the export. *Reset zoom* puts it back.
- **Pause to talk.** Tap the video to pause it while you keep talking. The export freezes that frame
  and mutes the video for the pause. *Pause all* stops both.
- **Change your mind after recording.** The take is saved raw, so you can still change the layout,
  window sizes, fit or fill, mirroring, both volumes and the sync, then export.
- **Edit on a timeline.** Split the take, trim either end of a clip and delete the parts you don't
  want; the video and your camera stay in step. The preview is drawn by the export engine
  itself, so it looks exactly like the finished video. Undo and redo everything.
- **Edit the video's own timing** while your camera keeps going: tap its strip on the timeline to
  pause a part (it carries on afterwards), skip a part, play it at 0.5x to 3x (voices keep their
  pitch) or end it early, and choose where it starts. One tap goes back to how you recorded it.
- **Zoom and pan** into the video or the camera, for the whole take or animated between
  keyframes (handy for pointing at part of a screen recording).
- **Background and spacing.** Put a gap around the windows with rounded corners, over a colour or
  a blurred copy of the video.
- **Captions from your voice, made on the iPhone.** One tap transcribes what you said, on the
  device (Apple's speech recognition; nothing is uploaded). Pick Classic, Bold or Highlight (the
  word being spoken lights up), move and resize them, and fix any word.
- **Text, pictures and videos on top.** Add titles in three styles and any colour, or a picture
  (PNG transparency kept) or video from Photos. Drag to move, pinch to resize, and set when each
  one shows.
- **Colour.** Brightness, contrast, saturation and warmth for the video and the camera, with
  presets (Vivid, Warm, Cool, Mono, Fade).
- **Cut yourself out.** Remove your background so only you stay in the camera window; in the
  bubble layout you appear right over the video.
- **Review before export.** Tap Review in the editor to check your mic, find long stretches
  without commentary, and jump to possible music or singing. Record a voice-over at a suggestion,
  pause the source during speech or lower its volume. Tap the video strip for Replay 3s.
  [How the review works](docs/reaction-review.md).
- **Mix the singer and backing separately.** Import two full-length tracks under Audio.
  [Make them locally on a Mac](docs/reaction-review.md#separate-a-performance-on-your-mac)
  or use Demucs with your fal.ai account. The original source stays intact.
- **Lower the video while you talk.** Uses caption timing and recorded voice-overs.
- **AutoCut.** Listens to your take on the iPhone and cuts the long pauses, "um"s and repeated
  words in one tap. You see how much shorter it gets first, and Undo brings it all back.
- **Sounds.** Sound effects (whoosh, pop, ding, boom, sad trombone and more) and music beds that
  come with the app, a voice-over recorded over the video, text read by the iPhone's voices, the
  sound of another video, or your own audio file. Music loops and dips while you talk.
- **Effects and transitions.** Flash, shake, zoom punch, glitch, blur, black and white, vignette
  and pulse at any moment, and a flash, dip to black, zoom, whip blur or glitch at every cut.
- **Auto enhance and Retouch.** One tap sets the light, colour and sharpness to suit the frame;
  Light my face brightens a face that sits too dark; Smooth skin softens skin and leaves eyes,
  hair and the background sharp. All on the iPhone.
- **Cover.** Tap the Cover tile before the first clip or open Cover in the toolbar.
  Slide across the filmstrip and use the arrows to fine-tune your frame, or choose Upload
  for a photo. Add a title with Text, then adjust its style, colour, size and position.
  Save updates the timeline and library. To Photos saves a separate full-size JPEG.
  The video opens as before. Publishing sends the image where custom thumbnails are
  supported. Instagram gets a frame offset only when you chose a video frame.
- **AI pictures and video (fal.ai key).** Media → AI picture draws a picture or sticker from a
  description; AI video makes a short clip from words or from the frame you're on. A picture on
  the video can be edited with words ("add sunglasses"), expanded to a new shape or upscaled.
- **AI clipper.** Listens to the take on the iPhone (laughing, cheering, loud moments and what you
  say) and suggests the best 15, 30 or 60 seconds; one tap makes it the video.
- **Translate captions** on the iPhone (iOS 26, with the language downloaded), or with a Claude
  key for other languages.
- **Teleprompter for reactions.** Tap the notes icon beside the camera switch to edit your
  private script. With a lyrics video, choose **My script** to read separate notes.
- **Carousel.** Saves frames spread across the finished video to Photos for a carousel post.
- **AI avatar (HeyGen key).** Media → AI avatar: pick a HeyGen avatar, type the script, and the
  video appears on the timeline when HeyGen has made it.
- **Check music (optional ACRCloud project).** Review and Publish can sample your mix and show
  recording and possible melody matches with timestamps. Matches cannot predict platform claims.
- **Write the post for me.** In Publish, Apple Intelligence writes the caption, hashtags and
  YouTube title from what you said, on the iPhone (iOS 26). Without it, a Claude key does it.
- **AI tools with your own key (optional).** Add an ElevenLabs API key in Settings → AI services
  for lifelike voices, sound effects and music from a description, and cleaning background noise
  out of your voice; a fal.ai key for AI pictures and video; a HeyGen key for avatars; an ACRCloud
  project for the music check; a Claude key writes posts and translates on iPhones without Apple
  Intelligence. Tools that need a key say so and stay off until it's added; keys stay in the
  iPhone's Keychain.
- **One take, every platform.** Export the same take as 9:16, 16:9, 1:1 and 4:5 in 1080p H.264.
- **React to photos too.** Import a picture (JPEG, HEIC, PNG and more) from Photos or Files. It
  stays on screen for the whole take, and the sound is just your mic.
- **Download from a link** on YouTube (normal videos and Shorts), TikTok, Instagram (Reels and
  posts), Facebook and X. The iPhone downloads by itself (yt-dlp runs inside the app, over your
  own connection), and a small server you run yourself takes over when the phone cannot.
- **Screen tutorials.** Mirror your Mac's screen live into the top window while the camera films
  you below, over the USB cable or Wi-Fi. The screen is recorded with the take, so it exports like
  any other video. See [docs/screen-mirroring.md](docs/screen-mirroring.md).
- **Publish everywhere at once.** Connect Instagram, your Facebook Page, YouTube, X and TikTok
  once, then post a finished video to any of them with one caption. See
  [docs/social-publishing.md](docs/social-publishing.md).
- **[Schedule videos on Mac](docs/macos.md).** Review numbered video packages, choose
  posting times for individual videos and check the calendar for overlaps. Administrators
  can control the queue, scheduling, calendar and archiving from **App features**.
- **See how your posts do.** Your server's `/admin` page shows every post's views, likes, comments
  and shares, followers over time, your top reactions across all platforms, your audience, the
  latest comments and what's left on your AI keys. The app reads them with your own logins. See
  [docs/self-hosting.md](docs/self-hosting.md#your-channels-on-the-dashboard).
- **Save and share.** Save to Photos or share straight to TikTok, Instagram and the rest.

## What you get

| 9:16 top and bottom | 9:16 bubble | 16:9 bubble |
|:---:|:---:|:---:|
| <img src="docs/screenshots/export-9x16-split.jpg" width="220"> | <img src="docs/screenshots/export-9x16-bubble.jpg" width="220"> | <img src="docs/screenshots/export-16x9-bubble.jpg" width="390"> |
| TikTok, Reels, Shorts | TikTok-style react | YouTube, Facebook, X |

These frames came straight out of the app's export engine. The examples use Blender's open movies
*Big Buck Bunny* as the video and *Sintel* as the "camera" (credits below).

## Screenshots

| Library | Export editor (9:16) | Export editor (16:9) | Downloader |
|:---:|:---:|:---:|:---:|
| <img src="docs/screenshots/app-library.png" width="200"> | <img src="docs/screenshots/app-export-9x16.png" width="200"> | <img src="docs/screenshots/app-export-16x9.png" width="200"> | <img src="docs/screenshots/app-downloader.png" width="200"> |

## How it works

```mermaid
flowchart LR
    subgraph iPhone
        A[Studio<br/>camera + video player] -->|camera.mov + play/pause timeline| B[(Library on the phone)]
        B --> C[Editor<br/>timeline, layout, zoom, background, sound]
        C --> D[Export engine<br/>AVFoundation + Core Image]
        D --> E[Photos / Share sheet]
        F[Downloader] --> B
    end
    F --> I[On-device engine<br/>embedded Python + yt-dlp]
    I <--> H[(YouTube, TikTok,<br/>Instagram, Facebook, X)]
    F <-.->|fallback: link in, MP4 out<br/>token protected| G[Download server<br/>FastAPI + yt-dlp + ffmpeg]
    G <--> H
```

- **The app** is Flutter. The studio records the camera with the `camera` plugin and logs every
  play, pause and seek of the video on the camera's clock.
- **The export engine** (`packages/reaction_composer`) is native Swift. It lays the video out along
  the camera timeline (play ranges and frozen frames), draws each window with a custom Core Image
  compositor, mixes both audio tracks and encodes with the iPhone's hardware encoder. Preview and
  export share one layout model, so what you see is what you get.
- **The on-device engine** (`app/ios/python`, `app/ios/Runner/DeviceEngine.swift`) runs yt-dlp in
  an embedded Python 3.14 (BeeWare's iOS support package). iOS apps cannot start other programs,
  so there is no ffmpeg or JavaScript runtime on the phone: the engine picks formats the iPhone can
  use as they are (H.264/HEVC and AAC over HTTPS), downloads a single file or separate video and
  audio, and the app merges them with AVFoundation without re-encoding. Downloading over the
  phone's own connection works for YouTube and Instagram, which often block data-centre servers.
- **The download server** (`server/`) is the fallback, for links the phone cannot handle. It runs
  on your Mac or any server, wraps yt-dlp with ffmpeg, converts everything to H.264/AAC so the
  iPhone can edit it, and keeps nothing: files are deleted after the app fetches them. There is no
  database anywhere; the app keeps its library in a file on the phone.
- **Screen mirroring** (`mirror/`, `packages/screen_mirror`). RV24 Mirror, a small Mac app, captures
  the screen with ScreenCaptureKit, encodes it with the Mac's hardware H.264 encoder and sends it
  to the phone through usbmuxd (the USB tunnel Xcode uses) or Bonjour on Wi-Fi. The phone shows it
  live and writes the same frames into an MP4 without re-encoding; after the take that file is the
  source video.

## Getting started

### Requirements

- An iPhone (iOS 15 or later) and a Mac with Xcode
- [Flutter](https://docs.flutter.dev/get-started/install) 3.47 or later
- For downloads: Python 3.11+ with [uv](https://docs.astral.sh/uv/) and ffmpeg on the Mac, or Docker

### 1. Install the app on your iPhone

```sh
git clone https://github.com/Round24Consult/reaction-studio.git
cd reaction-studio/app
flutter pub get
./ios/scripts/setup_python.sh   # Python for iOS + yt-dlp for the on-device engine (about 60 MB)
```

1. Connect the iPhone with a cable, unlock it and tap **Trust**. Turn on
   **Settings > Privacy & Security > Developer Mode**.
2. Open `ios/Runner.xcworkspace` in Xcode, select the **Runner** target, open
   **Signing & Capabilities** and choose your Apple ID as the **Team**. Change the bundle identifier
   to one of your own (for example `com.yourname.reactionstudio`). Alternatively, copy
   `ios/Flutter/Signing.xcconfig.example` to `ios/Flutter/Signing.xcconfig` (git-ignored) and put
   your team ID in it.
3. Install a release build, which keeps working when the Mac is unplugged:

   ```sh
   flutter devices                    # find your iPhone's id
   flutter run --release -d <iphone-id>
   ```

4. The first time, allow the app on the iPhone: **Settings > General > VPN & Device Management**,
   tap your developer profile, then **Trust**.

With a free Apple ID the app has to be reinstalled every 7 days. A paid developer account lasts a
year. If the phone stays on "connecting" in Xcode, turn off any VPN on the Mac and plug it in again.

### 2. Optional: start a download server as a backup

The iPhone downloads most links by itself (Settings > Download on this iPhone first). A server
catches the rest. On your Mac:

```sh
cd server
make setup   # first time only
make run
```

It prints an address such as `http://your-mac.local:8787` and a token. In the app open
**Settings**, enter both and tap **Save and test connection**. Keep the phone on the same Wi-Fi.

To run it on a server with Docker and HTTPS instead, see [docs/self-hosting.md](docs/self-hosting.md).

### 3. Make a reaction

1. Tap **New reaction** and choose what to react to: download a video from a link, import a
   video or photo from Photos or Files, or **Mirror your computer screen** (run
   `make -C mirror mirror` on your Mac first).
2. Pick the shape at the top (9:16, 16:9, 1:1, 4:5) and a layout at the bottom.
3. Wear headphones (AirPods work) so the video's sound doesn't get into your mic.
4. Tap the red button. After 3-2-1 the video starts. Tap the video to pause it and talk. (A photo
   just stays on screen.)
5. Tap stop. In the editor, split, trim and delete parts on the timeline (tap the video's strip
   to pause, skip or speed up just the video), and use **AutoCut**, **Sounds**, **Effects**, **Cover**, **Layout**,
   **Video**, **Captions**, **Text**, **Media**, **Zoom**, **Adjust**, **Background** and **Audio**
   to finish it. Then tap **Export**.
6. **Save to Photos** or **Share** it to the app you post with.

## Project layout

```
app/                          Flutter app
  lib/core/                   models, timeline and layout math, storage, download clients
  ios/python/                 on-device download engine (rs_engine.py) and its tests
  ios/scripts/                setup_python.sh (fetches Python for iOS), Xcode project patch
  lib/features/               library, studio, editor, downloader, settings screens
  integration_test/           native export, editor and real download tests (simulator)
packages/reaction_composer/   native export engine (Swift) + macOS test harness
packages/screen_mirror/       receives, shows and records a mirrored Mac screen (Swift)
mirror/                       RV24 Mirror, the Mac app that sends the screen, + its test harness
server/                       download server (FastAPI + yt-dlp), Dockerfile, compose.yml
docs/                         self-hosting guide and screenshots
```

## Development

```sh
# App: static checks and unit tests (timeline, layouts, models, download client)
cd app && flutter analyze && flutter test

# Export engine: renders fixture clips on macOS and checks pixels and audio of the output
cd packages/reaction_composer && python3 -I test_harness/run_tests.py

# On-device download engine: format choice and MP4 fixes (no network)
python3 -m pytest app/ios/python/tests

# Server: API tests with yt-dlp mocked, then a live smoke test against a running server
cd server && make test && make smoke
```

Integration tests run on an iOS simulator:

```sh
cd app
flutter test integration_test/export_pipeline_test.dart -d <simulator> --dart-define=FIXTURE_DIR=<dir>
# the editor: preview, play, scrub, split, delete, trim, background, zoom, undo, captions, text,
# colour, ducking, cut-out, sounds, AutoCut, effects, cover, auto enhance, export
flutter test integration_test/editor_flow_test.dart -d <simulator> --dart-define=FIXTURE_DIR=<dir2>
flutter test integration_test/download_flow_test.dart -d <simulator> \
  --dart-define=SERVER_URL=http://127.0.0.1:8787 --dart-define=TOKEN=<token>
# the embedded Python engine, downloading from YouTube and X:
flutter test integration_test/device_engine_test.dart -d <simulator>
```

`FIXTURE_DIR` needs `source.mp4`, `cam_rotated.mp4` and `photo.png`; `test_harness/run_tests.py`
shows how they are made. The editor test's folder needs a 20-second landscape `source.mp4` and a
20-second portrait `camera.mp4`, both with sound (speech in the camera clip lets it check
captions where the simulator has an on-device speech model), for example:

```sh
ffmpeg -f lavfi -i testsrc=size=1280x720:rate=30:duration=20 -f lavfi -i sine=frequency=440:duration=20 \
  -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest source.mp4
ffmpeg -f lavfi -i testsrc2=size=720x1280:rate=30:duration=20 -f lavfi -i sine=frequency=880:duration=20 \
  -c:v libx264 -pix_fmt yuv420p -c:a aac -shortest camera.mp4
```

### CI/CD

- **CI** (`.github/workflows/ci.yml`) runs on every pull request: Flutter analyze and tests, server
  tests, the on-device engine's tests and a Docker build. They must pass before a pull request
  can be merged. The export engine and screen mirroring tests on macOS and the iOS build run
  only when started by hand (**Actions > CI > Run workflow**), because GitHub's hosted Macs are
  often unavailable; run them before a release or after changing Swift code.
- **CD** (`.github/workflows/server-image.yml`) publishes the server image to
  `ghcr.io/round24consult/reaction-studio-server` on every merge to `main`. Deploying it to a server
  is optional and off by default; see [docs/self-hosting.md](docs/self-hosting.md).
- **Releases** (`.github/workflows/release.yml`) are made when you choose: push a version tag
  (`git tag v1.2.0 && git push origin v1.2.0`), or run the Release workflow on `main` with the
  version. It publishes a GitHub release listing the pull requests merged since the last one,
  with the RV24 Mirror Mac app attached. Text in `docs/releases/<tag>.md`, if present, goes first.

## Contributing

Issues and pull requests are welcome. `main` is protected: every change goes through a pull request
that passes CI and is merged by the maintainer.

1. Fork the repository and create a branch.
2. Make your change and run the checks above that apply.
3. Open a pull request describing what changed and how you tested it.

## Known issues

- `camera_avfoundation` is pinned to 0.11.0+1 in `app/pubspec.yaml`. Later versions rotate the
  camera preview and recording by 90 degrees on iPhone 17 models
  ([flutter/flutter#196204](https://github.com/flutter/flutter/issues/196204)). Remove the override
  once a fixed version is released.
- The iOS Simulator has no camera, so the studio screen only works on a real iPhone.

## Roadmap

- Android export (Media3 Transformer)
- Share-sheet extension: send a link from TikTok or Instagram straight to the downloader
- Live preview of the exact export, and layout changes in the middle of a take

## Responsible use

Reaction Studio is a tool. You are responsible for what you download and publish: respect
copyright and each platform's terms of service. Reactions that add commentary are more likely to be
treated as fair use, but that depends on your country and the video. Get permission when in doubt.

## Credits

- [yt-dlp](https://github.com/yt-dlp/yt-dlp) and [FFmpeg](https://ffmpeg.org) power the downloader;
  [BeeWare's Python-Apple-support](https://github.com/beeware/Python-Apple-support) runs Python on
  the iPhone.
- Example images use *Big Buck Bunny* (c) Blender Foundation, [peach.blender.org](https://peach.blender.org),
  and *Sintel* (c) Blender Foundation, [durian.blender.org](https://durian.blender.org), both under
  [CC BY 3.0](https://creativecommons.org/licenses/by/3.0/).

## License

[MIT](LICENSE) (c) 2026 Round24Consult
