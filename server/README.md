# Reaction Studio download server

A small FastAPI server that runs on your Mac and downloads source videos for the Reaction Studio
app with [yt-dlp](https://github.com/yt-dlp/yt-dlp). The phone talks to it over Wi-Fi.

## Run it

```sh
make setup   # creates .venv with uv; installs deno (YouTube JS runtime) if missing
make run     # prints the server URL(s) and the token to type into the app's Settings
```

On the first run a random token is written to `server/.env` as `RS_TOKEN`. To start the server
automatically at login, run `make install-launchd` (logs go to `data/server.log`).

Requirements: Python 3.11+, `uv`, `ffmpeg`/`ffprobe` (Homebrew), and `deno` for YouTube.

## Settings (`server/.env` or environment)

| Variable          | Default        | Meaning                                                       |
|-------------------|----------------|---------------------------------------------------------------|
| `RS_TOKEN`        | generated      | Bearer token the app must send                                |
| `RS_HOST`         | `0.0.0.0`      | Listen address                                                |
| `RS_PORT`         | `8787`         | Port                                                          |
| `RS_DATA_DIR`     | `server/data`  | Where job files live (deleted after 2h, or 30 min after fetch) |
| `RS_MAX_HEIGHT`   | `1080`         | Quality cap (short side, so vertical 1080x1920 counts as 1080p) |
| `RS_COOKIES_FILE` | unset          | Netscape cookies.txt for posts that need a login (Instagram/Facebook/X). Using your account this way can break those sites' terms. |
| `RS_FFMPEG_THREADS` | from the CPU quota | Threads ffmpeg may use. In a container it follows the CPU quota (1 on Render's free plan), so a 1080p conversion fits in 512 MB |
| `RS_X264_PRESET` | `ultrafast` under 1 CPU, else `veryfast` | libx264 preset for videos that have to be converted to H.264 |

## API (all `/v1` routes need `Authorization: Bearer <token>` except health)

- `GET /v1/health` -> `{"ok", "yt_dlp", "ffmpeg", "js_runtime"}`
- `POST /v1/resolve {"url"}` -> title, uploader, platform, duration, thumbnail, width, height,
  `is_short`, `qualities` (`best` first). 400 for a non-http(s) URL, 502 when yt-dlp can't read it.
- `POST /v1/downloads {"url", "quality": "best"|"1080"|"720"|"480"|"360"}` -> 202 `{"id", "status"}`
- `GET /v1/downloads/{id}` -> `status` (`queued`/`downloading`/`processing`/`done`/`error`),
  `progress` 0..1, `stage`, `title`, `filename`, `filesize`, `error`
- `GET /v1/downloads/{id}/file` -> the MP4 (409 until done)
- `DELETE /v1/downloads/{id}` -> 204

Every finished file is MP4 with H.264 or HEVC video and AAC/MP3 audio, so AVFoundation on the phone
can play and edit it. H.264 is preferred when the site offers it. Anything else (VP9, AV1, Opus) is
converted with ffmpeg (VideoToolbox first, then libx264).

## Tests

```sh
make test                      # API + media tests, yt-dlp mocked, ffmpeg-made fixtures
make run & make smoke          # live: one URL per platform from scripts/smoke_urls.txt
make update-ytdlp              # when a site stops working, update yt-dlp first
```
