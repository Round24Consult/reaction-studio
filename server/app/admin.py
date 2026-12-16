"""The admin dashboard at /admin: usage counts, the app's feature switches and the files on the server.

It is off until RS_ADMIN_PASSWORD is set. Signing in sets a signed cookie for 12 hours; every change
is a form post carrying a token tied to that cookie.
"""

from __future__ import annotations

import hashlib
import hmac
import html
import secrets
import shutil
import threading
import time
from dataclasses import dataclass
from typing import Any, Callable
from urllib.parse import parse_qs

from fastapi import APIRouter, HTTPException, Request, status
from fastapi.responses import HTMLResponse, RedirectResponse

from . import channels
from . import features as feature_list
from .jobs import JobManager
from .legal import _STYLE
from .store import Store, StoreError, site_of

COOKIE = "rs_admin"
SESSION = 12 * 3600
LOCK_WINDOW = 15 * 60
MAX_FAILS_PER_CLIENT = 5
MAX_FAILS_ALL = 20


class AdminAuth:
    def __init__(self, password: str, token: str):
        self.enabled = bool(password)
        self._password = password.encode()
        # Changing the password (or the server token) signs everyone out.
        self._key = hashlib.sha256(b"rs-admin\0" + self._password + b"\0" + token.encode()).digest()
        self._fails: dict[str, list[float]] = {}
        self._lock = threading.Lock()

    def _sign(self, text: str) -> str:
        return hmac.new(self._key, text.encode(), hashlib.sha256).hexdigest()

    def new_session(self, now: float | None = None) -> str:
        body = f"{int((now or time.time()) + SESSION)}.{secrets.token_hex(8)}"
        return f"{body}.{self._sign(body)}"

    def valid(self, cookie: str | None, now: float | None = None) -> bool:
        if not self.enabled or not cookie or cookie.count(".") != 2:
            return False
        body, _, sig = cookie.rpartition(".")
        if not hmac.compare_digest(sig, self._sign(body)):
            return False
        try:
            return int(body.split(".")[0]) > (now or time.time())
        except ValueError:
            return False

    def csrf(self, cookie: str) -> str:
        return self._sign("csrf:" + cookie)

    def locked(self, client: str, now: float | None = None) -> bool:
        now = now or time.time()
        with self._lock:
            for key in list(self._fails):
                self._fails[key] = [t for t in self._fails[key] if now - t < LOCK_WINDOW]
                if not self._fails[key]:
                    del self._fails[key]
            total = sum(len(v) for v in self._fails.values())
            return len(self._fails.get(client, [])) >= MAX_FAILS_PER_CLIENT or total >= MAX_FAILS_ALL

    def check_password(self, given: str, client: str) -> bool:
        ok = hmac.compare_digest(given.encode(), self._password)
        if not ok:
            with self._lock:
                self._fails.setdefault(client, []).append(time.time())
        return ok


@dataclass
class ServerFacts:
    """What the dashboard shows about the server itself."""

    started: float
    versions: Callable[[], dict[str, Any]]
    platforms: dict[str, bool]


def client_of(request: Request) -> str:
    # Render's proxy adds the address it saw last; earlier entries can be made up by the sender.
    forwarded = request.headers.get("x-forwarded-for", "")
    if forwarded:
        return forwarded.split(",")[-1].strip()
    return request.client.host if request.client else "?"


def is_https(request: Request) -> bool:
    return request.headers.get("x-forwarded-proto", request.url.scheme) == "https"


async def form_of(request: Request) -> dict[str, list[str]]:
    return parse_qs((await request.body()).decode("utf-8", "replace"), keep_blank_values=True)


def build_router(auth: AdminAuth, store: Store, manager: JobManager, facts: ServerFacts) -> APIRouter:
    router = APIRouter(prefix="/admin", include_in_schema=False)

    def to_dashboard(done: str | None = None, section: str = "") -> RedirectResponse:
        url = (f"/admin?done={done}" if done else "/admin") + (f"#{section}" if section else "")
        return RedirectResponse(url, status.HTTP_303_SEE_OTHER)

    async def signed_in_form(request: Request) -> dict[str, list[str]]:
        """The posted form, once the cookie and its form token check out."""
        cookie = request.cookies.get(COOKIE)
        if not auth.valid(cookie):
            raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Sign in again")
        form = await form_of(request)
        if not hmac.compare_digest((form.get("csrf") or [""])[0], auth.csrf(cookie)):
            raise HTTPException(status.HTTP_403_FORBIDDEN, "This form has expired. Reload the page.")
        return form

    @router.get("", response_class=HTMLResponse)
    def dashboard(request: Request, done: str | None = None) -> HTMLResponse:
        if not auth.enabled:
            return HTMLResponse(page("Admin", "<p>The dashboard is off. Set <code>RS_ADMIN_PASSWORD</code> "
                                     "in the server's environment to turn it on.</p>"), 503)
        cookie = request.cookies.get(COOKIE)
        if not auth.valid(cookie):
            return HTMLResponse(login_page(failed=done == "wrong", locked=done == "locked"))
        return HTMLResponse(render_dashboard(gather(store, manager, facts), auth.csrf(cookie), done))

    def channel_page(request: Request, active: str, title: str, draw) -> HTMLResponse:
        if not auth.enabled:
            raise HTTPException(status.HTTP_404_NOT_FOUND)
        cookie = request.cookies.get(COOKIE)
        if not auth.valid(cookie):
            return RedirectResponse("/admin", status.HTTP_303_SEE_OTHER)
        now = time.time()
        try:
            body = draw(channels.load(store, now), now)
        except StoreError as err:
            body = f'<div class="note"><b>The database didn\'t answer.</b> {html.escape(str(err))}</div>'
        return HTMLResponse(page(title, top(auth.csrf(cookie)) + channels.nav(active) + body + channels.SCRIPT))

    @router.get("/posts", response_class=HTMLResponse)
    def posts(request: Request, platform: str | None = None, sort: str = "new"):
        chosen = platform if platform in channels.PLATFORMS else None
        return channel_page(request, "posts", "Posts",
                            lambda ch, now: channels.posts_page(ch, now, chosen, "views" if sort == "views" else "new"))

    @router.get("/comments", response_class=HTMLResponse)
    def comments(request: Request):
        return channel_page(request, "comments", "Comments", channels.comments_page)

    @router.post("/login")
    async def login(request: Request) -> RedirectResponse:
        if not auth.enabled:
            raise HTTPException(status.HTTP_404_NOT_FOUND)
        client = client_of(request)
        if auth.locked(client):
            return to_dashboard("locked")
        given = ((await form_of(request)).get("password") or [""])[0]
        if not auth.check_password(given, client):
            return to_dashboard("wrong")
        response = to_dashboard()
        response.set_cookie(COOKIE, auth.new_session(), max_age=SESSION, path="/admin", httponly=True,
                            secure=is_https(request), samesite="strict")
        return response

    @router.post("/logout")
    async def logout(request: Request) -> RedirectResponse:
        await signed_in_form(request)
        response = to_dashboard()
        response.delete_cookie(COOKIE, path="/admin")
        return response

    @router.post("/features")
    async def save_features(request: Request) -> RedirectResponse:
        form = await signed_in_form(request)
        on = set(form.get("on", []))
        try:
            store.set_features({key: key in on for key in feature_list.KEYS})
        except StoreError:
            return to_dashboard("store-error", "features")
        return to_dashboard("features", "features")

    @router.post("/files/clear")
    async def clear_files(request: Request) -> RedirectResponse:
        await signed_in_form(request)
        for job in manager.all_jobs():
            if job.status not in ("queued", "downloading", "processing"):
                manager.delete(job.id)
        return to_dashboard("cleared", "files")

    @router.post("/files/{job_id}/delete")
    async def delete_file(job_id: str, request: Request) -> RedirectResponse:
        await signed_in_form(request)
        manager.delete(job_id)
        return to_dashboard("deleted", "files")

    return router


# -- data ----------------------------------------------------------------------------------------

DAY = 86400


def gather(store: Store, manager: JobManager, facts: ServerFacts, now: float | None = None) -> dict[str, Any]:
    now = now or time.time()
    data: dict[str, Any] = {"now": now, "store": store, "error": None, "counts": {}, "recent": [],
                            "features": feature_list.resolve({}), "channels": channels.Channels()}
    try:
        # One connection for the whole page: the database may be a long way from the server.
        rows = store.read_many([Store.FEATURES_QUERY, Store.counts_query(now - 30 * DAY, now - 7 * DAY),
                                Store.recent_query(25), *channels.queries(now)])
        data["features"] = feature_list.resolve(Store.parse_features(rows[0]))
        data["counts"] = Store.parse_counts(rows[1])
        data["recent"] = Store.parse_recent(rows[2])
        data["channels"] = channels.parse(rows[3:])
    except StoreError as err:
        data["error"] = str(err)
    files = []
    for job in sorted(manager.all_jobs(), key=lambda j: j.created, reverse=True):
        size = job.filesize
        if size is None and job.dir.is_dir():
            size = sum(p.stat().st_size for p in job.dir.rglob("*") if p.is_file())
        files.append({"id": job.id, "title": job.title or job.url, "site": site_of(job.url),
                      "status": job.status, "size": size or 0, "created": job.created,
                      "fetched": job.fetched_at is not None})
    data["files"] = files
    usage = shutil.disk_usage(manager.settings.data_dir) if manager.settings.data_dir.is_dir() else None
    data["disk_free"] = usage.free if usage else None
    data["uptime"] = now - facts.started
    data["versions"] = facts.versions()
    data["platforms"] = facts.platforms
    return data


def totals(counts: dict, kind: str, ok: bool | None = None) -> list[int]:
    """[ever, 30 days, 7 days] for one kind, all platforms; ok=None counts both outcomes."""
    out = [0, 0, 0]
    for (k, _platform, good), numbers in counts.items():
        if k == kind and (ok is None or good == ok):
            out = [a + b for a, b in zip(out, numbers)]
    return out


def by_platform(counts: dict, kind: str) -> dict[str, dict[bool, list[int]]]:
    out: dict[str, dict[bool, list[int]]] = {}
    for (k, platform, good), numbers in counts.items():
        if k == kind:
            out.setdefault(platform or "other", {}).setdefault(good, [0, 0, 0])
            out[platform or "other"][good] = [a + b for a, b in zip(out[platform or "other"][good], numbers)]
    return out


# -- pages ---------------------------------------------------------------------------------------

_ADMIN_STYLE = _STYLE + """
main{max-width:980px}
.cards{display:grid;grid-template-columns:repeat(auto-fit,minmax(170px,1fr));gap:12px;margin:18px 0}
.card,.box{background:#1d1824;border:1px solid #2c2536;border-radius:14px;padding:14px 16px}
.card b{display:block;font-size:28px;color:#fff}.card span{color:#9a92a8;font-size:13px}
table{width:100%;border-collapse:collapse;font-size:14px}
th,td{text-align:left;padding:7px 8px;border-bottom:1px solid #2c2536}th{color:#9a92a8;font-weight:600}
td.n,th.n{text-align:right;font-variant-numeric:tabular-nums}
.bad{color:#ff8a8a}.good{color:#7ee0a6}.note{background:#2a2030;border-left:3px solid #ff8ab3;
padding:10px 14px;border-radius:8px;margin:14px 0}
.flash{background:#18301f;border-left:3px solid #7ee0a6;padding:10px 14px;border-radius:8px;margin:14px 0}
.toggles{display:grid;grid-template-columns:repeat(auto-fit,minmax(220px,1fr));gap:4px 18px}
.toggles label{display:flex;align-items:center;gap:10px;padding:6px 0;cursor:pointer}
input[type=checkbox]{width:20px;height:20px;accent-color:#ff3f86}
button{background:#ff3f86;color:#fff;border:0;border-radius:9px;padding:8px 14px;font:inherit;cursor:pointer}
button.quiet{background:#2c2536}button.small{padding:4px 10px;font-size:13px}
input[type=password]{background:#1d1824;color:#fff;border:1px solid #3a3146;border-radius:9px;
padding:10px 12px;font:inherit;width:100%;box-sizing:border-box;margin:8px 0 14px}
.top{display:flex;justify-content:space-between;align-items:center;gap:12px}
h3{margin:18px 0 6px;font-size:15px;color:#cfc6dc}
""" + channels.STYLE

_DONE = {
    "features": "Saved. The app picks up the change the next time it opens or comes back to the front.",
    "deleted": "File deleted.",
    "cleared": "Finished files deleted.",
    "store-error": "Couldn't save: the database didn't answer. Try again.",
}


def page(title: str, body: str) -> str:
    return f"""<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex">
<title>{html.escape(title)} · RV24</title><style>{_ADMIN_STYLE}</style></head><body><main>
{body}</main></body></html>"""


def login_page(failed: bool = False, locked: bool = False) -> str:
    message = ""
    if locked:
        message = '<p class="bad">Too many wrong passwords. Try again in 15 minutes.</p>'
    elif failed:
        message = '<p class="bad">Wrong password.</p>'
    return page("Admin", f"""
<header><div class="logo">RV</div><h1>RV24 admin</h1></header>
<form method="post" action="/admin/login" class="box" style="max-width:360px;margin-top:24px">
{message}<label>Password<input type="password" name="password" autofocus autocomplete="current-password"></label>
<button type="submit">Sign in</button></form>""")


def _size(n: int | None) -> str:
    if n is None:
        return "?"
    for unit in ("B", "KB", "MB", "GB"):
        if n < 1024 or unit == "GB":
            return f"{n:.0f} {unit}" if unit == "B" else f"{n:.1f} {unit}"
        n /= 1024
    return f"{n:.1f} GB"


def _ago(seconds: float) -> str:
    seconds = max(0, seconds)
    if seconds < 90:
        return "just now"
    for size, unit in ((86400, "day"), (3600, "hour"), (60, "min")):
        if seconds >= size:
            n = int(seconds // size)
            return f"{n} {unit}{'s' if n != 1 and unit != 'min' else ''} ago"
    return "just now"


def _span(seconds: float) -> str:
    return _ago(seconds).removesuffix(" ago").replace("just now", "under a minute")


_KIND_LABELS = {"download": "Downloads", "export": "Exports", "post": "Posts", "source": "Sources added",
                "login": "Account connections"}
_PLATFORM_LABELS = {"instagram": "Instagram", "facebook": "Facebook", "youtube": "YouTube", "x": "X",
                    "tiktok": "TikTok", "meta": "Meta", "text": "Write something", "photos": "Photos",
                    "files": "Files", "screen": "Computer screen", "download": "Download from a link"}


def _label(platform: str | None) -> str:
    return _PLATFORM_LABELS.get(platform or "", platform or "other")


def _numbers(row: list[int], failed: list[int] | None = None) -> str:
    cells = []
    for i in (2, 1, 0):
        extra = f' <span class="bad">({failed[i]} failed)</span>' if failed and failed[i] else ""
        cells.append(f'<td class="n">{row[i]}{extra}</td>')
    return "".join(cells)


def _platform_table(counts: dict, kind: str, title: str) -> str:
    rows = by_platform(counts, kind)
    if not rows:
        return ""
    body = "".join(
        f"<tr><td>{html.escape(_label(name))}</td>{_numbers(r.get(True, [0, 0, 0]), r.get(False))}</tr>"
        for name, r in sorted(rows.items(), key=lambda kv: -sum(sum(v) for v in kv[1].values())))
    return (f'<h3>{title}</h3><table><tr><th></th><th class="n">7 days</th><th class="n">30 days</th>'
            f'<th class="n">All time</th></tr>{body}</table>')


def top(csrf: str) -> str:
    hidden = f'<input type="hidden" name="csrf" value="{html.escape(csrf)}">'
    return f"""<div class="top"><header><div class="logo">RV</div><h1>RV24 admin</h1></header>
<form method="post" action="/admin/logout">{hidden}<button class="quiet small">Sign out</button></form></div>"""


def render_dashboard(data: dict[str, Any], csrf: str, done: str | None = None) -> str:
    esc = html.escape
    counts = data["counts"]
    store: Store = data["store"]
    hidden = f'<input type="hidden" name="csrf" value="{esc(csrf)}">'
    parts = [top(csrf), channels.nav("overview")]

    def flash(*kinds: str) -> str:
        if done not in kinds:
            return ""
        css = "note" if done == "store-error" else "flash"
        return f'<div class="{css}">{esc(_DONE[done])}</div>'
    if data["error"]:
        parts.append(f'<div class="note"><b>The database didn\'t answer.</b> {esc(data["error"])}<br>'
                     "Switches show their defaults (on) until it does.</div>")
    elif not store.lasting:
        parts.append('<div class="note">Switches and counts are kept on the server\'s own disk, which a host '
                     "like Render's free plan wipes on every restart. Set <code>RS_DATABASE_URL</code> to a "
                     "Postgres database (for example a free Neon one) to keep them.</div>")

    if not data["error"]:
        parts.append(channels.overview(data["channels"], data["now"]))
    parts.append('<h2 id="activity">App activity</h2>')
    downloads, exports, posts = totals(counts, "download", True), totals(counts, "export"), totals(counts, "post", True)
    failed_dl, failed_posts = totals(counts, "download", False), totals(counts, "post", False)
    files = data["files"]
    parts.append(f"""<div class="cards">
<div class="card"><span>Downloads · 7 days</span><b>{downloads[2]}</b><span>{failed_dl[2]} failed</span></div>
<div class="card"><span>Exports · 7 days</span><b>{exports[2]}</b><span>{exports[0]} all time</span></div>
<div class="card"><span>Posts · 7 days</span><b>{posts[2]}</b><span>{failed_posts[2]} failed</span></div>
<div class="card"><span>Files on the server</span><b>{len(files)}</b><span>{_size(sum(f['size'] for f in files))}</span></div>
</div>""")

    rows = []
    for kind in ("download", "export", "post", "source", "login"):
        ok, bad = totals(counts, kind, True), totals(counts, kind, False)
        rows.append(f"<tr><td>{_KIND_LABELS[kind]}</td>{_numbers(ok, bad)}</tr>")
    parts.append('<table><tr><th></th><th class="n">7 days</th><th class="n">30 days</th>'
                 f'<th class="n">All time</th></tr>{"".join(rows)}</table>')
    parts.append(_platform_table(counts, "post", "Posts by platform"))
    parts.append(_platform_table(counts, "download", "Downloads by site"))
    parts.append(_platform_table(counts, "source", "What you reacted to"))

    groups = []
    for group, items in feature_list.groups().items():
        boxes = "".join(
            f'<label><input type="checkbox" name="on" value="{esc(f.key)}"'
            f'{" checked" if data["features"].get(f.key, True) else ""} onchange="this.form.submit()">'
            f"{esc(f.label)}</label>" for f in items)
        groups.append(f'<h3>{esc(group)}</h3><div class="toggles">{boxes}</div>')
    parts.append(f"""<h2 id="features">App features</h2>
<p class="muted">Untick a feature to hide it in the app. Changes save as you click and reach the app the next
time it opens or comes back to the front.</p>{flash("features", "store-error")}
<form method="post" action="/admin/features" class="box">{hidden}{"".join(groups)}
<noscript><p><button type="submit">Save</button></p></noscript></form>""")

    if files:
        file_rows = "".join(
            f"<tr><td>{esc(f['title'][:80])}</td><td>{esc(_label(f['site']))}</td><td>{esc(f['status'])}"
            f"{' · fetched' if f['fetched'] else ''}</td><td class=\"n\">{_size(f['size'])}</td>"
            f"<td>{_ago(data['now'] - f['created'])}</td><td>"
            f'<form method="post" action="/admin/files/{esc(f["id"])}/delete">{hidden}'
            '<button class="quiet small">Delete</button></form></td></tr>' for f in files)
        file_table = (f'<table><tr><th>Title</th><th>Site</th><th>Status</th><th class="n">Size</th>'
                      f"<th>Downloaded</th><th></th></tr>{file_rows}</table>"
                      f'<form method="post" action="/admin/files/clear" style="margin-top:10px">{hidden}'
                      '<button class="quiet">Delete all finished files</button></form>')
    else:
        file_table = '<p class="muted">No files on the server.</p>'
    parts.append(f"""<h2 id="files">Files on the server</h2>
<p class="muted">Videos the server downloaded for the app. They are deleted by themselves 30 minutes after the
app fetches them, and at most 2 hours after the download.</p>{flash("deleted", "cleared")}{file_table}""")

    if data["recent"]:
        recent = "".join(
            f"<tr><td>{_ago(data['now'] - e['at'])}</td><td>{esc(_KIND_LABELS.get(e['kind'], e['kind']))}</td>"
            f"<td>{esc(_label(e['platform']))}</td><td class=\"{'good' if e['ok'] else 'bad'}\">"
            f"{'OK' if e['ok'] else 'Failed'}</td><td class=\"muted\">{esc((e['detail'] or '')[:90])}</td></tr>"
            for e in data["recent"])
        parts.append(f"<h2>Recent activity</h2><table>{recent}</table>")

    versions = data["versions"]
    platforms = ", ".join(name for name, on in data["platforms"].items() if on) or "none"
    store_text = (f"Postgres at {esc(store.where)}" if store.lasting
                  else "SQLite on the server's disk (reset on restart)")
    parts.append(f"""<h2>Server</h2><table>
<tr><td>Running for</td><td>{_span(data['uptime'])}</td></tr>
<tr><td>Posting set up for</td><td>{esc(platforms)}</td></tr>
<tr><td>Dashboard storage</td><td>{store_text}</td></tr>
<tr><td>yt-dlp</td><td>{esc(str(versions.get('yt_dlp')))}</td></tr>
<tr><td>ffmpeg</td><td>{'yes' if versions.get('ffmpeg') else 'missing'}</td></tr>
<tr><td>JavaScript runtime</td><td>{esc(str(versions.get('js_runtime') or 'none'))}</td></tr>
<tr><td>Free disk</td><td>{_size(data['disk_free'])}</td></tr>
</table>""")
    parts.append(channels.SCRIPT)
    return page("Admin", "\n".join(p for p in parts if p))
