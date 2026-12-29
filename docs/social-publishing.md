# Post to Instagram, Facebook, YouTube, X and TikTok

After an export, **Publish** posts the video to the accounts you pick, at the same time:

| Platform | What it posts | Notes |
|---|---|---|
| Instagram | Reel | Needs a professional (Creator or Business) account linked to a Facebook Page |
| Facebook | Page Reel (vertical, 3-90 s) or Page video | Pages only: no app can post to a personal profile |
| YouTube | Short (vertical, up to 3 min) or video | Public, unlisted or private |
| X | Post with the video | Up to 2 min 20 s without X Premium; pay-per-use API credits |
| TikTok | Draft in your TikTok inbox | Until TikTok audits the app, apps can't post publicly; you finish the post in TikTok |

## How it works

- You connect each account once in **Settings > Accounts for posting**. The platform's own login
  page opens; the app never sees your password. The resulting tokens stay in the iPhone's Keychain.
- Videos upload **straight from the device** to the platforms you choose.
- Your server handles login steps that need an app secret, forwards the login redirect at
  **`https://<your-server>/oauth/callback`** and temporarily hosts Instagram cover images.

## Custom video covers

The publish sheet uses the export's JPEG. The Mac queue reads `video_cover.jpg` beside
`video.mp4`. Keep the JPEG at or below 2,000,000 bytes. The dashboard switch
**Posting → Custom video covers** is on by default. Turning it off keeps previews local
for new reviews and pauses queued uploads with a previously selected cover for review.

- **Instagram** receives [a cover URL with the Reel](https://github.com/fbsamples/reels_publishing_apis/blob/main/insta_reels_publishing_api_sample/README.md).
  Use a publicly reachable HTTPS server. Anyone with the random link can fetch the JPEG
  until the app deletes it after confirmation or it expires after 20 minutes. If hosting
  fails, the app sends the video with a frame instead and reports the issue.
- **Facebook** receives the [preferred thumbnail](https://developers.facebook.com/docs/graph-api/reference/video/thumbnails/)
  for the Page video or Reel once processing finishes. Page permissions and eligibility apply.
- **YouTube** receives the [cover after processing](https://developers.google.com/youtube/v3/docs/thumbnails/set).
  Shorts may still show a video frame.
- **X** receives an extra image upload and a [preview metadata request](https://docs.x.com/x-api/media/create-media-metadata).
  These can use API credits. X may decline the preview or display a frame.
- **TikTok** stays manual in the queue. If you send a draft from the export sheet,
  finish the post and choose its cover in TikTok.

**Cover sent** records the platform response. The final crop and image shown can vary
across feeds. Use **Retry cover** for a failed Facebook or YouTube cover. That button
targets the existing video. Instagram and X previews are submitted during publishing.

## One-time setup

Each platform needs a free developer app of your own. Below, replace `<your-server>` with your
server's address (for example `reaction-studio-xxxx.onrender.com`).

When you are done, the server needs these settings. On Render: **Environment** of the service.

| Variable | Value | Secret? |
|---|---|---|
| `RS_META_APP_ID` | Meta app ID | no |
| `RS_META_APP_SECRET` | Meta app secret | **yes** |
| `RS_META_CONFIG_ID` | Facebook Login for Business configuration ID | no |
| `RS_GOOGLE_IOS_CLIENT_ID` | Google iOS OAuth client ID | no |
| `RS_GOOGLE_DESKTOP_CLIENT_ID` | Google Desktop app OAuth client ID (Mac) | no |
| `RS_GOOGLE_DESKTOP_CLIENT_SECRET` | Google Desktop app OAuth client secret | **yes** |
| `RS_X_CLIENT_ID` | X OAuth 2.0 client ID | no |
| `RS_TIKTOK_CLIENT_KEY` | TikTok client key | no |
| `RS_TIKTOK_CLIENT_SECRET` | TikTok client secret | **yes** |
| `RS_PUBLIC_URL` | `https://<your-server>` (Render sets `RENDER_EXTERNAL_URL` itself, so not needed there) | no |

Platforms you don't set up simply stay off in the app.

### Meta: Instagram and Facebook

1. On your phone: switch Instagram to a **Creator** account (Settings > Account type and tools),
   create a **Facebook Page**, and link the two (Instagram > Settings > Accounts Center).
2. At [developers.facebook.com](https://developers.facebook.com), create an app of the
   **Business** type. Add **Facebook Login for Business** (or Facebook Login).
3. In the login settings, add `https://<your-server>/oauth/callback` to **Valid OAuth Redirect URIs**.
4. The app asks for `pages_show_list`, `pages_read_engagement`, `pages_manage_posts`,
   `business_management`, `instagram_basic` and `instagram_content_publish`. While the app is in
   **development mode**, these work for you (the app's admin) without App Review. Keep it that way
   if only you use it.
5. **Facebook Login for Business > Configurations > Create configuration**: General, User access
   token, and the six permissions above. Put its **Configuration ID** in `RS_META_CONFIG_ID` (the
   login then asks for exactly those permissions).
6. **App settings > Basic**: put the App ID in `RS_META_APP_ID` and the App Secret in
   `RS_META_APP_SECRET`.

### YouTube

1. At [console.cloud.google.com](https://console.cloud.google.com), create a project and enable the
   **YouTube Data API v3**.
2. Set up the OAuth consent screen (External) and add your Google account as a **test user**. In
   testing mode Google stops refresh tokens after 7 days, so you would reconnect weekly; publishing
   the consent screen "in production" avoids that (Google shows an "unverified app" warning, which
   is fine for your own use).
3. **Credentials > Create OAuth client ID > iOS**, bundle ID `com.reactionstudio.reactionStudio`.
   Put the client ID (`....apps.googleusercontent.com`) in `RS_GOOGLE_IOS_CLIENT_ID`. iOS clients
   have no secret.
4. Google has restricted uploads from unaudited API projects to private videos. If your first
   upload comes out private and can't be made public, request an audit through the
   [YouTube API audit form](https://support.google.com/youtube/contact/yt_api_form).

For the Mac app, add a **Desktop app** OAuth client in the same Google Cloud project.
Set its ID and secret in the backend environment using the desktop variables above,
then deploy this backend update. Keep the iOS client configuration in place.
The Mac uses a temporary `http://127.0.0.1:<port>/oauth2redirect` callback and PKCE.
The authenticated `/v1/social/config` response exposes the desktop client ID and
`youtube_desktop` readiness flag, never the client secret. Token exchange and refresh
use the authenticated `/v1/social/google-desktop/token` and `/refresh` routes.
Do not commit OAuth credential JSON files or environment values to GitHub.

### X

1. At [developer.x.com](https://developer.x.com), create a project and an app.
2. **User authentication settings**: OAuth 2.0, type **Native App** (a public client, no secret),
   permissions **Read and write**, callback `https://<your-server>/oauth/callback`.
3. Put the **OAuth 2.0 Client ID** in `RS_X_CLIENT_ID`.
4. X's API is pay-per-use: add credits in the developer console. Each post and upload uses some.

### TikTok

1. At [developers.tiktok.com](https://developers.tiktok.com), create an app and add **Login Kit**
   and the **Content Posting API** with the scopes `user.info.basic` and `video.upload` (and, for the
   dashboard, `user.info.stats` and `video.list`).
2. Add `https://<your-server>/oauth/callback` as the redirect URI (web).
3. Put the **Client key** in `RS_TIKTOK_CLIENT_KEY` and the **Client secret** in
   `RS_TIKTOK_CLIENT_SECRET`.
4. Until TikTok reviews the app, use its sandbox with your TikTok account as a test user. Videos go
   to your TikTok inbox as drafts. Direct public posting needs TikTok's Content Posting audit.

## Numbers for the dashboard

The admin dashboard (`/admin`) shows your posts' views, likes, comments, followers and audience.
The app reads them with the same logins, so each platform needs a few more permissions; after
adding them, tap **Reconnect** next to each account in **Settings > Accounts for posting**.

- **Meta**: add `instagram_manage_insights` and `instagram_manage_comments` to the Instagram use
  case, and `read_insights`, `pages_read_user_content` and `pages_manage_engagement` to the Page
  use case, then add all five to the configuration in `RS_META_CONFIG_ID` (or make a new one and
  update `RS_META_CONFIG_ID`). Development mode is still enough for the app's admin.
- **YouTube**: enable the **YouTube Analytics API** in the same Google Cloud project and add the
  `yt-analytics.readonly` scope on the OAuth consent screen (Data access). Views, likes and
  comments work without it; watch time and audience need it.
- **TikTok**: add the scopes `user.info.stats` and `video.list` (Display API). TikTok shares no
  comments or audience with apps.
- **X**: nothing to add, but X charges for every read: the app reads your 20 newest posts at most
  once a day, and shows "X needs API credits" when the developer account has none.

Accounts connected before you add these keep posting as before; the dashboard says which ones to
reconnect for the missing numbers.

## Use it

1. **Settings > Accounts for posting**: tap **Connect** for each platform. The first login may take
   a minute if your free server is asleep.
2. Export a reaction, open it, and tap **Publish to your accounts**. Pick the platforms, write one
   caption (and a YouTube title), and tap **Post**. Keep the app open while it uploads. Each
   platform shows its progress and a link when it's live.
3. Export 9:16 for Reels, Shorts and TikTok, and 16:9 for normal YouTube videos; the sheet tells you
   what each platform will make of the video you opened.

## Troubleshooting

- **"Not set up on your server yet"**: the server lacks that platform's settings (see the table).
- **A login expired**: tap Disconnect and Connect again. Meta Page tokens don't expire; YouTube, X
  and TikTok renew themselves.
- **Instagram is greyed out**: your Page has no linked Instagram professional account, or you
  connected before linking it. Link it, then connect again.
- **"No Facebook Page found"**: create a Page, or make sure you chose it when Facebook asked which
  Pages the app may use.
- **Facebook asks you to reconnect for a video over 90 seconds**: longer videos go through Meta's
  resumable upload, which takes your Facebook login (kept since this change) and not the Page's.
  Reconnect Instagram & Facebook once. That login lasts about 60 days; reconnect when Facebook says
  it expired. Reels (vertical, 3-90 s) don't need it.
- **X cuts the caption**: an account without X Premium gets 280, counted X's way: a link is 23
  whatever its length, an emoji 2, and so are symbols such as • and …. The sheet shows the count
  when X is ticked; a longer caption is cut after the last word that fits, never inside a link.
- **TikTok says "In your TikTok inbox" but the video isn't on your profile**: it's a draft until you
  post it. Open the TikTok app on your phone, find the notification in **Inbox**, and finish the post
  there. The TikTok website doesn't show these drafts. If TikTok refuses the video, the app shows
  TikTok's reason.
