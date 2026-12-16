# Running the download server

The app downloads videos through a small server you run yourself. It wraps
[yt-dlp](https://github.com/yt-dlp/yt-dlp) and ffmpeg, converts every video to an iPhone-friendly
H.264/AAC MP4 and hands it to the app. It keeps no database: jobs live in memory and files are
deleted 30 minutes after the app fetches them (or after 2 hours).

Every request needs the server's token, so only people you give it to can use your server.

## Option 1: on your Mac (simplest)

```sh
cd server
make setup   # first time: creates .venv, installs deno if missing
make run     # prints the address and token for the app's Settings
```

The phone must be on the same Wi-Fi. `make install-launchd` starts the server at login.

A home connection is the most reliable place to run it: YouTube often asks data-centre servers to
"sign in to confirm you're not a bot", and Instagram answers them with "too many requests". The app
downloads on the iPhone itself first (Settings > Download on this iPhone first), so a server in a
data centre mostly catches links the phone cannot handle; TikTok and X work fine from one.

## Option 2: Docker (any Linux server or NAS)

```sh
cd server
echo "RS_TOKEN=$(openssl rand -base64 24)" > .env
docker compose up -d
```

`compose.yml` uses the published image `ghcr.io/round24consult/reaction-studio-server:latest`
(amd64 and arm64) and only listens on `127.0.0.1:8787`. To build the image yourself instead, run
`docker compose build`.

Settings (environment variables):

| Variable | Default | Meaning |
|---|---|---|
| `RS_TOKEN` | required | Shared secret the app sends as `Authorization: Bearer ...` |
| `RS_MAX_HEIGHT` | `1080` | Highest quality offered (short side of the video) |
| `RS_COOKIES_FILE` | unset | Netscape cookies file for posts that need a login. Uses your account; check the site's terms |
| `RS_BIND` / `RS_PORT` | `127.0.0.1` / `8787` | Where compose publishes the port |

### Put it behind HTTPS

Never send the token over plain HTTP on the internet. Point a domain at the server and let a
reverse proxy add HTTPS.

Caddy (gets the certificate automatically):

```caddyfile
react.example.com {
	reverse_proxy 127.0.0.1:8787
}
```

nginx (with a certificate from certbot):

```nginx
server {
    listen 443 ssl;
    server_name react.example.com;
    ssl_certificate     /etc/letsencrypt/live/react.example.com/fullchain.pem;
    ssl_certificate_key /etc/letsencrypt/live/react.example.com/privkey.pem;

    location / {
        proxy_pass http://127.0.0.1:8787;
        proxy_set_header Host $host;
        proxy_read_timeout 300s;   # resolving a link can take a while
        proxy_buffering off;       # stream finished videos straight to the phone
    }
}
```

Then enter `https://react.example.com` and the token in the app's Settings.

## Option 3: Render (free, no server to look after)

Render's free web service runs the server from this repository and gives it an
`https://<name>.onrender.com` address with HTTPS. It sleeps after 15 minutes without requests and
takes about a minute to wake, and its files are wiped whenever it sleeps, which suits this server:
downloads are deleted once the phone has them anyway.

1. In the Render dashboard choose **New > Web Service** and connect your fork of this repository.
2. Set **Language** to Docker, **Branch** to `main` and **Root Directory** to `server` (leave
   Dockerfile Path `./Dockerfile` and the build context `.`). Choose the **Free** compute plan.
3. Add the environment variables `RS_TOKEN` (use **Generate**) and `PORT` = `8787`. The token must
   be set here: one the server generated itself would be lost each time the service sleeps.
4. Under **Health Checks** set the path to `/v1/health`, then deploy.
5. Enter the `onrender.com` address and the `RS_TOKEN` value in the app's Settings.

With Root Directory set to `server`, Render redeploys on every push to `main` that changes the
server, so the GitHub deploy step below is not needed.

## Admin dashboard

`https://<your-server>/admin` shows how the app is used (downloads, exports, posts per platform,
what you reacted to), lists the videos on the server with a delete button, and has a switch for
every app feature: untick one and the app hides it the next time it opens or comes back to the
front. A fresh install asks `reaction-studio-5gia.onrender.com` for its switches until you set a
server in Settings; build with `--dart-define=RS_SERVER_URL=https://<your-server>` to change that.

1. Add `RS_ADMIN_PASSWORD` to the server's environment (on Render: **Environment**). Use a long
   password; sign-in locks for 15 minutes after five wrong tries.
2. On Render's free plan, also give it a database, or the switches and counts reset each time the
   service sleeps: create a free project at [neon.tech](https://neon.tech), copy its connection
   string (`postgresql://...?sslmode=require`) and add it as `RS_DATABASE_URL`. The server creates
   its tables by itself.
3. Save and let Render redeploy, then open `/admin`. The **Server** section at the bottom says
   where the switches are kept.

### Your channels on the dashboard

The app also sends your channels' numbers, read with the logins on your iPhone (the server never
holds a social login): when it opens or comes back to the front (at most every 3 hours), after you
post, and when you tap **Send now** in **Settings > Accounts for posting**. The dashboard then shows:

- **Overview**: followers per platform with their change over 7 and 30 days, growth charts,
  your top reactions (views added up across every platform you posted them to), audience by
  country, age and gender, what's left on your AI keys, and which logins need reconnecting.
- **Posts**: every post with its views, likes, comments and shares, grouped by reaction, the best
  and weakest posts, and the days and hours your posts did best.
- **Comments**: the latest comments from Instagram, Facebook and YouTube.

Views, reach, watch time and audience need the extra permissions in
[social-publishing.md](social-publishing.md#numbers-for-the-dashboard); reconnect each account
once after adding them. X bills every read, so the app reads X at most once a day; untick
**Include X** under **Dashboard** to stop it, or **Send your channels' numbers here** to stop it all.

## Automatic deploys from GitHub

Every merge to `main` that touches `server/` publishes a new image
(`.github/workflows/server-image.yml`). The deploy step after it stays off until you configure it:

1. On the server, create a user that can run Docker (e.g. `deploy`), put `server/compose.yml` and
   an `.env` with `RS_TOKEN` in `/opt/reaction-studio`, and run `docker compose up -d` once.
2. In the repository settings add the variables `DEPLOY_HOST` (and optionally `DEPLOY_USER`,
   `DEPLOY_DIR`) and the secrets `DEPLOY_SSH_KEY` (a private key for that user) and
   `DEPLOY_KNOWN_HOSTS` (output of `ssh-keyscan your-server`).
3. The next merge pulls the new image and restarts the container.

## Keeping yt-dlp current

Sites change often and yt-dlp follows quickly. On a Mac run `make update-ytdlp`. For Docker,
Dependabot opens a weekly pull request that bumps `server/uv.lock`; merging it publishes a new image.

## API

All routes except `/v1/health` need the bearer token.

| Method | Path | Purpose |
|---|---|---|
| GET | `/v1/health` | Versions of yt-dlp, ffmpeg and the JS runtime |
| POST | `/v1/resolve` `{"url"}` | Title, platform, duration, thumbnail, Short or not, available qualities |
| POST | `/v1/downloads` `{"url", "quality"}` | Starts a download job (`best`, `1080`, `720`, `480`, `360`) |
| GET | `/v1/downloads/{id}` | Status, progress (0-1) and stage |
| GET | `/v1/downloads/{id}/file` | The finished MP4 |
| DELETE | `/v1/downloads/{id}` | Removes the job and its file |
