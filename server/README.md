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
| `RS_META_APP_ID`, `RS_META_APP_SECRET`, `RS_META_CONFIG_ID` | unset | Meta app (and its Login for Business configuration), for posting to Instagram and a Facebook Page (see docs/social-publishing.md) |
| `RS_GOOGLE_IOS_CLIENT_ID` | unset | Google iOS OAuth client, for YouTube |
| `RS_X_CLIENT_ID` | unset | X OAuth 2.0 client ID (native app) |
| `RS_TIKTOK_CLIENT_KEY`, `RS_TIKTOK_CLIENT_SECRET` | unset | TikTok app |
| `RS_PUBLIC_URL` | `RENDER_EXTERNAL_URL` | The server's https address, for the login redirect `/oauth/callback` |
| `RS_TIKTOK_SITE_VERIFICATION` | unset | TikTok URL-prefix verification codes (comma-separated): the server answers `/tiktok<code>.txt` |
| `RS_ADMIN_PASSWORD` | unset | Turns on the admin dashboard at `/admin` (usage counts, the app's feature switches, files on the server) |
| `RS_DATABASE_URL` | unset | Postgres address (for example a free [Neon](https://neon.tech) database) where the dashboard keeps switches and counts. Without it they go to SQLite in `RS_DATA_DIR`, which Render's free plan wipes on every restart |

## API

Send `Authorization: Bearer <token>` on `/v1` requests except for health, features and the
temporary cover image reads below.

- `GET /v1/health` -> `{"ok", "yt_dlp", "ffmpeg", "js_runtime"}`
- `POST /v1/resolve {"url"}` -> title, uploader, platform, duration, thumbnail, width, height,
  `is_short`, `qualities` (`best` first). 400 for a non-http(s) URL, 502 when yt-dlp can't read it.
- `POST /v1/downloads {"url", "quality": "best"|"1080"|"720"|"480"|"360"}` -> 202 `{"id", "status"}`
- `GET /v1/downloads/{id}` -> `status` (`queued`/`downloading`/`processing`/`done`/`error`),
  `progress` 0..1, `stage`, `title`, `filename`, `filesize`, `error`
- `GET /v1/downloads/{id}/file` -> the MP4 (409 until done)
- `DELETE /v1/downloads/{id}` -> 204
- `GET /v1/social/config` -> public ids of the platforms set up for posting, and the login redirect
- `POST /v1/social/covers` accepts raw `image/jpeg` up to 2 MiB and returns 201 with a random
  32-character hex `id`. The Posting switches for Instagram and Custom video covers control uploads.
- `GET` and `HEAD /v1/social/covers/{id}.jpg` serve the image to anyone with the link for up to
  20 minutes. Use a public HTTPS address for Instagram and keep the URL out of app logs.
- `DELETE /v1/social/covers/{id}` revokes the link early and returns 204.
- `GET /v1/features` (no token) -> `{"features": {"source.download": true, ...}}`, every app feature
  the dashboard can switch off (503 when the database doesn't answer, so the app keeps what it had)
- `POST /v1/events {"kind": "export"|"post"|"source", "platform", "ok", "detail"}` -> 202, counted for
  the dashboard
- `GET /admin` -> the admin dashboard (password from `RS_ADMIN_PASSWORD`)
- `POST /v1/social/meta/token {"code", "redirect_uri"}` -> long-lived Meta user token
- `POST /v1/social/tiktok/token {"code", "redirect_uri"}`, `POST /v1/social/tiktok/refresh {"refresh_token"}`
- `GET /oauth/callback?...` (no token) -> 302 to `rv24://oauth?...`, the platforms' login redirect into the app

Instagram covers stay in memory on one server process. The server keeps up to 16 covers and
validates up to two uploads at once. A restart clears the links. Run a single worker and
instance with this setup. Videos still upload directly to the platforms.

Every finished download is MP4 with H.264 or HEVC video and AAC/MP3 audio, so AVFoundation on the phone
can play and edit it. H.264 is preferred when the site offers it. Anything else (VP9, AV1, Opus) is
converted with ffmpeg (VideoToolbox on a Mac, otherwise libx264).

## Tests

```sh
make test                      # API + media tests, yt-dlp mocked, ffmpeg-made fixtures
make run & make smoke          # live: one URL per platform from scripts/smoke_urls.txt
make update-ytdlp              # when a site stops working, update yt-dlp first
```
