"""The Terms of Service and Privacy Policy pages (platforms such as TikTok require links to both)."""

from __future__ import annotations

UPDATED = "29 December 2026"
REPO = "https://github.com/Round24Consult/reaction-studio"

_STYLE = """
body{margin:0;background:#141119;color:#ece8f2;font:16px/1.6 -apple-system,BlinkMacSystemFont,"Segoe UI",
Roboto,Helvetica,Arial,sans-serif}
main{max-width:760px;margin:0 auto;padding:40px 22px 64px}
header{display:flex;align-items:center;gap:14px;margin-bottom:8px}
.logo{width:44px;height:44px;border-radius:11px;background:linear-gradient(135deg,#FF8A4C,#FF3F86 50%,#6A35FF);
display:grid;place-items:center;font-weight:800;color:#fff;letter-spacing:-.5px}
h1{font-size:28px;margin:0}h2{font-size:19px;margin:28px 0 6px}
p,li{color:#d6d0df}a{color:#ff8ab3}.muted{color:#9a92a8;font-size:14px}
"""


def _page(title: str, body: str) -> str:
    return f"""<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>{title} · RV24</title><style>{_STYLE}</style></head><body><main>
<header><div class="logo">RV</div><h1>{title}</h1></header>
<p class="muted">RV24 (Reaction Studio) · Last updated {UPDATED}</p>
{body}
<h2>Contact</h2>
<p>Questions or requests: open an issue at <a href="{REPO}/issues">{REPO}/issues</a>.</p>
</main></body></html>"""


PRIVACY = _page("Privacy Policy", f"""
<p>RV24 is an iPhone and Mac app for recording reaction videos and tutorials and posting them to your own
social media accounts. It is open source: <a href="{REPO}">{REPO}</a>. This policy explains what
data it handles and where that data goes.</p>

<h2>Data stored on your device</h2>
<ul>
<li>Your recordings, imported videos and photos, mirrored screen recordings and exported videos.</li>
<li>Your app settings and library.</li>
<li>The access tokens for the social accounts you connect (Instagram, Facebook, YouTube, X, TikTok),
stored in your device’s Keychain.</li>
</ul>
<p>When you post a video, the app sends the video and any selected cover as described below.</p>

<h2>The download server</h2>
<p>When the iPhone cannot download a video link by itself, it sends the link to the download server,
which downloads the video and hands the file back to the app. Downloaded files are deleted 30 minutes
after the app fetches them, and at most 2 hours after the download. The server has no user accounts.
The hosting provider keeps standard request logs (time, address, request path) for operating the
service.</p>

<h2>Usage counts</h2>
<p>For the app owner's dashboard, the server counts what happens: downloads (which site, whether it
worked), exports, posts (which platform, whether it worked, and the platform's reason when it
failed), the kind of thing you reacted to and account connections. For these counts it stores only what
happened and when, in the owner's own database: no videos, captions, account names, tokens or other
personal details. It also stores which app features the owner has switched on.</p>

<h2>Your channels' numbers</h2>
<p>So the app owner's dashboard can show how their posts do, the app reads the connected accounts'
own posts and numbers (views, reach, likes, comments, shares, saves, watch time, followers, follower
counts by country, age and gender, and the latest comments on those posts) with the logins kept on
the iPhone, and sends them to the server, which keeps them in the owner's own database. It also sends
how much is left on the AI keys added in the app and when each login expires. The logins and API
keys themselves never leave the iPhone. The owner can turn this off in the dashboard, and
disconnecting an account stops it for that account.</p>

<h2>Connecting social media accounts</h2>
<ul>
<li>You sign in on the platform's own page; RV24 never sees your password.</li>
<li>For Meta (Instagram, Facebook) and TikTok, the server exchanges the one-time login code for an
access token, because that step needs the app's secret key. It passes the token to your iPhone and
does not store it.</li>
<li>RV24 only uses the permissions you grant: to show your account name, to upload the videos you
choose to post, and to read your own posts' numbers for the dashboard described above. With TikTok
it uses the <code>user.info.basic</code>, <code>user.info.stats</code>, <code>video.upload</code> and
<code>video.list</code> scopes: it reads your display name and follower counts, sends the video to
your TikTok inbox as a draft, which you finish and post in TikTok, and reads your public videos'
view, like, comment and share counts.</li>
<li>Videos upload directly from your device to the platforms you select.</li>
<li>When you use a custom Instagram cover, the app sends the JPEG to the download server.
The server keeps it in memory for up to 20 minutes so Instagram can fetch it. Anyone with the
random link can view the image until it expires or the app removes it. The link may appear
in the hosting provider's request logs.</li>
<li>You can disconnect an account at any time in RV24's Settings, and revoke RV24's access in the
platform's own settings (for example TikTok: Settings and privacy, Security, Manage app permissions).</li>
</ul>

<h2>Sharing</h2>
<p>We do not sell or rent your data, and RV24 shows no ads. The app shares data with the
server as described above and with the platforms you select under their own privacy policies.</p>

<h2>Children</h2>
<p>RV24 is not directed at children under 13, and social platforms set their own minimum ages.</p>

<h2>Changes</h2>
<p>If this policy changes, the new version is published on this page with a new date.</p>
""")

TERMS = _page("Terms of Service", f"""
<p>These terms apply to RV24 (Reaction Studio), an open-source iPhone app for recording reaction
videos and tutorials and posting them to your own social media accounts
(<a href="{REPO}">{REPO}</a>). By using RV24 you agree to them.</p>

<h2>Your content and your accounts</h2>
<ul>
<li>You are responsible for what you record, download and publish with RV24, including having the
rights to any videos you react to or show.</li>
<li>When you post through RV24, you also agree to each platform's terms (for example TikTok's Terms of
Service and Community Guidelines). RV24 only posts what you choose, to the accounts you connect.</li>
<li>Respect copyright: reactions that add commentary are more likely to be fair use, but that depends
on where you live and on the video.</li>
</ul>

<h2>The service</h2>
<ul>
<li>RV24 and its download server are provided as they are, without warranties. Platforms change their
services, and downloads or posting can stop working.</li>
<li>Do not use RV24 to break the law, to infringe others' rights, or to abuse the platforms or the
server.</li>
<li>The source code is available under the MIT License.</li>
</ul>

<h2>Liability</h2>
<p>To the extent the law allows, the authors of RV24 are not liable for any damages from using it.</p>

<h2>Changes</h2>
<p>These terms may change; the current version is always on this page.</p>
""")


HOME = f"""<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>RV24 · Reaction Studio</title><style>{_STYLE}
.hero{{text-align:center;padding-top:30px}}.hero .logo{{width:96px;height:96px;border-radius:24px;font-size:36px;margin:0 auto 18px}}
.links a{{margin:0 10px}}</style></head><body><main class="hero">
<div class="logo">RV</div>
<h1>RV24</h1>
<p>Record reaction videos, reviews and tech tutorials on your iPhone: the video or your Mac's screen
on top, you on camera below. Export for TikTok, Reels, Shorts and YouTube, and post to your own
accounts in one go.</p>
<p class="links"><a href="/privacy">Privacy Policy</a> · <a href="/terms">Terms of Service</a> ·
<a href="{REPO}">Source code</a></p>
</main></body></html>"""
