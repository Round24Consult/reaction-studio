"""Your channels on the admin dashboard.

The app reads your posts and numbers with the logins in the iPhone's Keychain and sends them here
(POST /v1/stats); the server never holds a social login. This module checks what arrives, keeps
it in the database (the latest snapshots, one row per day and platform, every post's last-known
numbers) and draws the Overview sections and the Posts and Comments pages.
"""

from __future__ import annotations

import calendar
import html
import json
import logging
import time
from dataclasses import dataclass, field
from typing import Annotated, Any, Literal
from urllib.parse import urlencode, urlsplit

from pydantic import BaseModel, ConfigDict, Field, ValidationError

from .store import Query, Store

log = logging.getLogger("reaction_studio.channels")

PLATFORMS = ("instagram", "facebook", "youtube", "tiktok", "x")
LABELS = {"instagram": "Instagram", "facebook": "Facebook", "youtube": "YouTube", "tiktok": "TikTok", "x": "X"}
# One fixed colour per platform (validated for colour-blind separation and contrast on the card surface).
COLORS = {"instagram": "#338ced", "facebook": "#e76624", "youtube": "#00a888", "tiktok": "#d28e05",
          "x": "#e24d8b"}
ACCENT = "#338ced"
BLANK = "data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7"
SURFACE = "#1d1824"
MAX_BODY = 2 * 1024 * 1024
STALE = 24 * 3600
DAY = 86400
GROWTH_DAYS = 120

Platform = Literal["instagram", "facebook", "youtube", "tiktok", "x"]
Count = Annotated[int, Field(ge=0, le=10**15)] | None
Amount = Annotated[float, Field(ge=0, le=1e15)] | None
Short = Annotated[str, Field(max_length=200)] | None
Title = Annotated[str, Field(max_length=500)] | None
Url = Annotated[str, Field(max_length=2500)] | None
Body = Annotated[str, Field(max_length=2200)] | None


class _In(BaseModel):
    model_config = ConfigDict(extra="ignore")


class Post(_In):
    id: Annotated[str, Field(min_length=1, max_length=200)]
    url: Url = None
    thumb: Url = None
    title: Title = None
    kind: Short = None
    at: float | None = None
    views: Count = None
    likes: Count = None
    comments: Count = None
    shares: Count = None
    saves: Count = None
    reach: Count = None
    watch_sec: Amount = None
    minutes: Amount = None


class Account(_In):
    name: Short = None
    followers: Count = None
    following: Count = None
    posts: Count = None
    views: Count = None
    likes: Count = None
    views_28d: Count = None
    reach_28d: Count = None
    engaged_28d: Count = None


class Comment(_In):
    id: Short = None
    post_id: Short = None
    post_title: Title = None
    author: Short = None
    text: Body = None
    at: float | None = None
    likes: Count = None
    url: Url = None


Shares = Annotated[dict[Annotated[str, Field(max_length=60)], Annotated[float, Field(ge=0, le=1e12)]],
                   Field(max_length=80)]


class Audience(_In):
    country: Shares = Field(default_factory=dict)
    age: Shares = Field(default_factory=dict)
    gender: Shares = Field(default_factory=dict)


class Report(_In):
    account: Account | None = None
    posts: Annotated[list[Post], Field(max_length=200)] = Field(default_factory=list)
    audience: Audience | None = None
    comments: Annotated[list[Comment], Field(max_length=200)] = Field(default_factory=list)
    error: Body = None
    needs_reconnect: bool = False
    notes: Annotated[list[Annotated[str, Field(max_length=300)]], Field(max_length=20)] = Field(default_factory=list)
    fetched_at: float | None = None


class KeyState(_In):
    service: Annotated[str, Field(max_length=40)]
    label: Short = None
    plan: Short = None
    used: Amount = None
    limit: Amount = None
    remaining: Amount = None
    unit: Short = None
    resets_at: float | None = None
    error: Body = None
    url: Url = None


class Login(_In):
    service: Annotated[str, Field(max_length=40)]
    label: Short = None
    name: Short = None
    expires_at: float | None = None
    refreshable: bool = False
    problem: Body = None


class Link(_In):
    platform: Platform
    id: Annotated[str, Field(min_length=1, max_length=200)]
    project: Annotated[str, Field(max_length=120)]
    title: Title = None


class Snapshot(_In):
    version: int = 1
    taken_at: float
    tz_offset_min: Annotated[int, Field(ge=-900, le=900)] = 0
    platforms: dict[Platform, Report] = Field(default_factory=dict)
    keys: Annotated[list[KeyState], Field(max_length=20)] = Field(default_factory=list)
    logins: Annotated[list[Login], Field(max_length=10)] = Field(default_factory=list)
    links: Annotated[list[Link], Field(max_length=5000)] = Field(default_factory=list)


def problem(err: ValidationError) -> str:
    """The first thing wrong with a snapshot, for the app's log."""
    first = err.errors(include_url=False, include_input=False)[0]
    where = ".".join(str(p) for p in first.get("loc", ()))
    return f"{where}: {first.get('msg', 'invalid')}"


# -- storing -------------------------------------------------------------------------------------

POST_COLUMNS = ("platform", "post_id", "project", "project_title", "posted_at", "url", "title", "thumb", "kind",
                "views", "likes", "comments", "shares", "saves", "reach", "watch_sec", "minutes", "updated")


def local_day(at: float, tz_offset_min: int) -> str:
    return time.strftime("%Y-%m-%d", time.gmtime(at + tz_offset_min * 60))


def save(store: Store, snap: Snapshot, now: float | None = None) -> None:
    """Keeps a snapshot: the whole of it (the last 3), a day row per platform and every post's numbers."""
    now = now or time.time()
    taken = min(snap.taken_at, now)
    stored = store.read_many([("SELECT platform, post_id, views, project FROM stat_posts", ())])[0]
    known_views: dict[tuple[str, str], int] = {(p, i): v for p, i, v, _ in stored if v is not None}
    unlinked = {(p, i) for p, i, _, project in stored if project is None}
    links = {(link.platform, link.id): link for link in snap.links}

    statements: list[Query] = [
        ("INSERT INTO stat_snapshots (at, body) VALUES (?, ?)", (now, snap.model_dump_json())),
        ("DELETE FROM stat_snapshots WHERE at NOT IN (SELECT at FROM stat_snapshots ORDER BY at DESC LIMIT 3)", ()),
    ]
    post_rows, daily_rows, sent = [], [], set()
    for name, report in snap.platforms.items():
        for p in report.posts:
            link = links.get((name, p.id))
            sent.add((name, p.id))
            if p.views is not None:
                known_views[(name, p.id)] = p.views
            post_rows.append((name, p.id, link.project if link else None, link.title if link else None, p.at, p.url,
                              p.title, p.thumb, p.kind, p.views, p.likes, p.comments, p.shares, p.saves, p.reach,
                              p.watch_sec, p.minutes, now))
        if report.account is not None:
            a = report.account
            views = a.views
            if views is None:
                platform_views = [v for (p, _), v in known_views.items() if p == name]
                views = sum(platform_views) if platform_views else None
            day = local_day(min(report.fetched_at or taken, now), snap.tz_offset_min)
            daily_rows.append((day, name, a.followers, views, a.posts))
    statements += Store.upsert("stat_posts", POST_COLUMNS, ("platform", "post_id"), post_rows,
                               keep=POST_COLUMNS[2:-1])
    statements += Store.upsert("stat_daily", ("day", "platform", "followers", "views", "posts"), ("day", "platform"),
                               daily_rows, keep=("followers", "views", "posts"))
    # Posts kept from earlier snapshots that a reaction now claims.
    for key in sorted(unlinked - sent):
        link = links.get(key)
        if link:
            statements.append(("UPDATE stat_posts SET project = ?, project_title = ? WHERE platform = ? AND post_id = ?",
                               (link.project, link.title, key[0], key[1])))
    store.write(statements)


# -- reading -------------------------------------------------------------------------------------

@dataclass
class Channels:
    snapshot: Snapshot | None = None
    received: float | None = None
    daily: dict[str, list[tuple[str, int | None, int | None, int | None]]] = field(default_factory=dict)
    posts: list[dict[str, Any]] = field(default_factory=list)

    @property
    def tz(self) -> int:
        return self.snapshot.tz_offset_min if self.snapshot else 0


def queries(now: float) -> list[Query]:
    since = time.strftime("%Y-%m-%d", time.gmtime(now - GROWTH_DAYS * DAY))
    return [
        ("SELECT at, body FROM stat_snapshots ORDER BY at DESC LIMIT 1", ()),
        ("SELECT day, platform, followers, views, posts FROM stat_daily WHERE day >= ? ORDER BY day", (since,)),
        (f"SELECT {', '.join(POST_COLUMNS)} FROM stat_posts", ()),
    ]


def parse(rows: list[list[tuple]]) -> Channels:
    latest, daily_rows, post_rows = rows
    out = Channels()
    if latest:
        at, body = latest[0]
        out.received = at
        try:
            out.snapshot = Snapshot.model_validate_json(body)
        except ValidationError:
            log.warning("the stored channel snapshot no longer reads; waiting for the next one")
    for day, platform, followers, views, posts in daily_rows:
        out.daily.setdefault(platform, []).append((day, followers, views, posts))
    out.posts = [dict(zip(POST_COLUMNS, r)) for r in post_rows]
    return out


def load(store: Store, now: float | None = None) -> Channels:
    return parse(store.read_many(queries(now or time.time())))


# -- figures -------------------------------------------------------------------------------------

def compact(n: float | None) -> str:
    """1,284 / 12.9K / 4.2M: in full under 10,000."""
    if n is None:
        return "–"
    a = abs(n)
    for size, suffix in ((1e9, "B"), (1e6, "M"), (1e4, "K")):
        if a >= size:
            div = 1e3 if suffix == "K" else size
            return f"{n / div:.1f}".rstrip("0").rstrip(".") + suffix
    return f"{int(round(n)):,}"


def _value_on_or_before(points: list[tuple[str, int | None]], day: str) -> int | None:
    best = None
    for d, v in points:
        if d <= day and v is not None:
            best = v
    return best


def change(points: list[tuple[str, int | None]], days: int, today: str) -> int | None:
    """How much the last value moved since [days] ago, when there's a value from back then."""
    known = [(d, v) for d, v in points if v is not None]
    if len(known) < 2:
        return None
    then_day = time.strftime("%Y-%m-%d", time.gmtime(calendar.timegm(time.strptime(today, "%Y-%m-%d")) - days * DAY))
    then = _value_on_or_before(known, then_day)
    if then is None:
        then = known[0][1]
        if known[0][0] == known[-1][0]:
            return None
    return known[-1][1] - then


@dataclass
class Reaction:
    project: str | None
    title: str
    views: dict[str, int] = field(default_factory=dict)
    posts: list[dict[str, Any]] = field(default_factory=list)

    @property
    def total(self) -> int:
        return sum(self.views.values())


def reactions(posts: list[dict[str, Any]]) -> list[Reaction]:
    """Posts grouped by the reaction they came from, most-viewed first; unlinked posts last."""
    groups: dict[str | None, Reaction] = {}
    for p in posts:
        r = groups.setdefault(p["project"], Reaction(p["project"], p["project_title"] or "Reaction"))
        if p["project_title"]:
            r.title = p["project_title"]
        r.posts.append(p)
        if p["views"] is not None:
            r.views[p["platform"]] = r.views.get(p["platform"], 0) + p["views"]
    linked = sorted((r for k, r in groups.items() if k is not None), key=lambda r: -r.total)
    if None in groups:
        groups[None].title = "Not linked to a reaction"
        linked.append(groups[None])
    return linked


WEEKDAYS = ("Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday")


def timing(posts: list[dict[str, Any]], tz: int) -> tuple[list[tuple[str, int, float]], list[tuple[int, int, float]]]:
    """Average views by weekday and by hour you posted (your phone's time)."""
    by_day: dict[int, list[int]] = {}
    by_hour: dict[int, list[int]] = {}
    for p in posts:
        if p["views"] is None or not p["posted_at"]:
            continue
        t = time.gmtime(p["posted_at"] + tz * 60)
        by_day.setdefault(t.tm_wday, []).append(p["views"])
        by_hour.setdefault(t.tm_hour, []).append(p["views"])
    days = [(WEEKDAYS[d], len(v), sum(v) / len(v)) for d, v in sorted(by_day.items())]
    hours = sorted(((h, len(v), sum(v) / len(v)) for h, v in by_hour.items()), key=lambda x: -x[2])
    return days, hours


# -- drawing -------------------------------------------------------------------------------------

esc = html.escape


def safe_url(url: str | None) -> str | None:
    """Only http(s) addresses go into a page."""
    if not url:
        return None
    try:
        scheme = urlsplit(url).scheme.lower()
    except ValueError:
        return None
    return url if scheme in ("http", "https") else None


def link(url: str | None, text: str) -> str:
    safe = safe_url(url)
    if not safe:
        return esc(text)
    return f'<a href="{esc(safe)}" target="_blank" rel="noopener noreferrer">{esc(text)}</a>'


def when(at: float | None, tz: int) -> str:
    if not at:
        return "–"
    return time.strftime("%d %b %Y", time.gmtime(at + tz * 60))


def ago(seconds: float) -> str:
    seconds = max(0.0, seconds)
    if seconds < 90:
        return "just now"
    for size, unit in ((DAY, "day"), (3600, "hour"), (60, "min")):
        if seconds >= size:
            n = int(seconds // size)
            return f"{n} {unit}{'s' if n != 1 and unit != 'min' else ''} ago"
    return "just now"


STYLE = f"""
nav.tabs{{display:flex;gap:6px;margin:18px 0 4px;flex-wrap:wrap}}
nav.tabs a{{padding:6px 12px;border-radius:9px;background:#1d1824;color:#cfc6dc;text-decoration:none;font-size:14px}}
nav.tabs a.on{{background:#2c2536;color:#fff;font-weight:600}}
.stat b{{font-size:30px;font-weight:600}}.stat .delta{{font-size:13px}}
.card .delta.up{{color:#53c556}}.card .delta.down{{color:#ff8a8a}}
.spark{{display:block;margin-top:6px}}
.multiples{{display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:12px}}
.chart{{position:relative}}.chart svg{{width:100%;height:auto;display:block;outline:none}}
.chart svg:focus-visible{{box-shadow:0 0 0 2px #9887ef;border-radius:6px}}
.tip{{position:absolute;pointer-events:none;background:#0b0b0b;border:1px solid rgba(255,255,255,.1);
border-radius:8px;padding:6px 9px;font-size:13px;white-space:nowrap;display:none;z-index:2}}
.tip b{{display:block;font-size:15px;color:#efefef}}.tip span{{color:#9c9c9c}}
.seg{{display:flex;gap:2px;height:8px;min-width:80px}}.seg i{{display:block;height:8px}}
.seg i:first-child{{border-radius:4px 0 0 4px}}.seg i:last-child{{border-radius:0 4px 4px 0}}
.seg i:only-child{{border-radius:4px}}
.legend{{display:flex;gap:14px;flex-wrap:wrap;font-size:13px;color:#9c9c9c;margin:6px 0}}
.legend i{{display:inline-block;width:10px;height:10px;border-radius:2px;margin-right:6px;vertical-align:-1px}}
.bars{{display:grid;grid-template-columns:minmax(60px,auto) 1fr 48px;gap:6px 10px;align-items:center;font-size:13px}}
.bars .track{{height:10px}}.bars .fill{{height:10px;background:{ACCENT};border-radius:0 4px 4px 0;min-width:2px}}
.bars .v{{text-align:right;font-variant-numeric:tabular-nums;color:#cfc6dc}}
.thumb{{width:44px;height:44px;border-radius:8px;object-fit:cover;background:#2c2536;display:block}}
.meter{{height:8px;border-radius:4px;background:#173052;overflow:hidden;width:140px}}
.meter i{{display:block;height:8px;background:{ACCENT};border-radius:4px}}
.meter.warn i{{background:#fbb315}}
.filters{{display:flex;gap:6px;flex-wrap:wrap;margin:10px 0}}
.filters a{{font-size:13px;padding:4px 10px;border-radius:8px;background:#1d1824;color:#cfc6dc;text-decoration:none}}
.filters a.on{{background:#2c2536;color:#fff}}
.comment{{border-bottom:1px solid #2c2536;padding:10px 0}}.comment p{{margin:4px 0;white-space:pre-wrap}}
.small{{font-size:13px;color:#9a92a8}}
details summary{{cursor:pointer;color:#cfc6dc}}
"""

# Hover and keyboard readout for the line charts: a crosshair snaps to the nearest day.
SCRIPT = """<script>
document.querySelectorAll('.chart svg[data-points]').forEach(function (svg) {
  var pts = JSON.parse(svg.dataset.points), tip = svg.parentNode.querySelector('.tip');
  var cross = svg.querySelector('.cross'), dot = svg.querySelector('.hover-dot'), idx = pts.length - 1;
  function show(i) {
    idx = Math.max(0, Math.min(pts.length - 1, i));
    var p = pts[idx];
    cross.setAttribute('x1', p.x); cross.setAttribute('x2', p.x); cross.style.display = '';
    dot.setAttribute('cx', p.x); dot.setAttribute('cy', p.y); dot.style.display = '';
    tip.textContent = '';
    var b = document.createElement('b'); b.textContent = p.v; tip.appendChild(b);
    var s = document.createElement('span'); s.textContent = p.d; tip.appendChild(s);
    var box = svg.getBoundingClientRect(), scale = box.width / svg.viewBox.baseVal.width;
    tip.style.display = 'block';
    tip.style.left = Math.min(box.width - tip.offsetWidth, Math.max(0, p.x * scale - tip.offsetWidth / 2)) + 'px';
    tip.style.top = Math.max(0, p.y * scale - tip.offsetHeight - 12) + 'px';
  }
  function hide() { cross.style.display = 'none'; dot.style.display = 'none'; tip.style.display = 'none'; }
  svg.addEventListener('pointermove', function (e) {
    var box = svg.getBoundingClientRect(), x = (e.clientX - box.left) * svg.viewBox.baseVal.width / box.width;
    var best = 0;
    pts.forEach(function (p, i) { if (Math.abs(p.x - x) < Math.abs(pts[best].x - x)) best = i; });
    show(best);
  });
  svg.addEventListener('pointerleave', hide);
  svg.addEventListener('focus', function () { show(idx); });
  svg.addEventListener('blur', hide);
  svg.addEventListener('keydown', function (e) {
    if (e.key === 'ArrowLeft') { show(idx - 1); e.preventDefault(); }
    if (e.key === 'ArrowRight') { show(idx + 1); e.preventDefault(); }
  });
});
</script>"""


def nav(active: str) -> str:
    tabs = (("overview", "/admin", "Overview"), ("posts", "/admin/posts", "Posts"),
            ("comments", "/admin/comments", "Comments"))
    on = ' class="on"'
    return '<nav class="tabs">' + "".join(
        f'<a href="{href}"{on if key == active else ""}>{label}</a>' for key, href, label in tabs) + "</nav>"


def freshness(ch: Channels, now: float) -> str:
    snap = ch.snapshot
    if snap is None:
        return ('<div class="note">No channel numbers yet. On your iPhone open Settings → Accounts for posting → '
                "<b>Send now</b>. The app then sends them by itself every few hours while you use it.</div>")
    age = now - min(snap.taken_at, now)
    text = f"Numbers from your iPhone, read {ago(age)}."
    if age > STALE:
        return (f'<div class="note">{text} They\'re over a day old: open the app (or tap <b>Send now</b> in '
                "Settings) to bring them up to date.</div>")
    return f'<p class="muted">{text}</p>'


def _points(ch: Channels, platform: str, column: int) -> list[tuple[str, int | None]]:
    return [(row[0], row[column]) for row in ch.daily.get(platform, [])]


def _today(ch: Channels, now: float) -> str:
    return local_day(now, ch.tz)


def sparkline(values: list[int], width: int = 120, height: int = 26) -> str:
    """A small trend in the quiet ink, the latest point in the accent."""
    if len(values) < 2:
        return ""
    lo, hi = min(values), max(values)
    span = (hi - lo) or 1
    step = (width - 8) / (len(values) - 1)
    xy = [(4 + i * step, 4 + (height - 8) * (1 - (v - lo) / span)) for i, v in enumerate(values)]
    path = " ".join(f"{'M' if i == 0 else 'L'}{x:.1f},{y:.1f}" for i, (x, y) in enumerate(xy))
    x, y = xy[-1]
    return (f'<svg class="spark" width="{width}" height="{height}" viewBox="0 0 {width} {height}" aria-hidden="true">'
            f'<path d="{path}" fill="none" stroke="#6f6680" stroke-width="2" stroke-linejoin="round" '
            f'stroke-linecap="round"/><circle cx="{x:.1f}" cy="{y:.1f}" r="4" fill="{ACCENT}" stroke="{SURFACE}" '
            'stroke-width="2"/></svg>')


def _delta(n: int | None, period: str) -> str:
    if n is None:
        return f'<span class="delta muted">no change yet · {period}</span>'
    if n == 0:
        return f'<span class="delta muted">no change · {period}</span>'
    cls, mark = ("up", "▲ +") if n > 0 else ("down", "▼ −")
    return f'<span class="delta {cls}">{mark}{compact(abs(n))}</span> <span class="delta muted">· {period}</span>'


def channel_cards(ch: Channels, now: float) -> str:
    snap = ch.snapshot
    if snap is None or not snap.platforms:
        return ""
    today = _today(ch, now)
    cards = []
    for name in PLATFORMS:
        report = snap.platforms.get(name)
        if report is None:
            continue
        a = report.account
        follow_word = "Subscribers" if name == "youtube" else "Followers"
        if a is None:
            body = f'<p class="bad">{esc(report.error or "No numbers this time.")}</p>'
            if report.needs_reconnect:
                body += '<p class="small">Reconnect this account in the app\'s Settings.</p>'
            cards.append(f'<div class="card"><span>{LABELS[name]}</span>{body}</div>')
            continue
        followers = _points(ch, name, 1)
        values = [v for _, v in followers if v is not None][-12:]
        extra = []
        if a.views_28d is not None:
            extra.append(f"{compact(a.views_28d)} views · 28 days")
        elif a.views is not None:
            extra.append(f"{compact(a.views)} views in all")
        if a.posts is not None:
            extra.append(f"{compact(a.posts)} posts")
        notes = "".join(f'<p class="small">{esc(n)}</p>' for n in report.notes[:3])
        if report.needs_reconnect and not any(n.startswith("Reconnect") for n in report.notes):
            notes += '<p class="small">Reconnect in the app for more numbers.</p>'
        cards.append(f"""<div class="card stat"><span>{LABELS[name]} · {follow_word.lower()}</span>
<b>{compact(a.followers)}</b><div>{_delta(change(followers, 7, today), "7 days")}</div>
<div>{_delta(change(followers, 30, today), "30 days")}</div>{sparkline(values)}
<span>{esc(" · ".join(extra))}</span>{notes}</div>""")
    return '<h2 id="channels">Your channels</h2><div class="cards">' + "".join(cards) + "</div>"


def _nice_ticks(lo: float, hi: float, count: int = 3) -> list[float]:
    if hi <= lo:
        hi = lo + 1
    raw = (hi - lo) / count
    mag = 10 ** len(str(int(raw))) / 10 if raw >= 1 else 1
    step = next(m * mag for m in (1, 2, 2.5, 5, 10) if m * mag >= raw)
    start = (lo // step) * step
    ticks = []
    t = start
    while t <= hi + step * 0.001:
        ticks.append(t)
        t += step
    if ticks[-1] < hi:
        ticks.append(ticks[-1] + step)
    return ticks


def line_chart(points: list[tuple[str, int]], label: str, tz_note: str = "") -> str:
    """One series over time: 2px line, recessive grid, end dot with its value, crosshair on hover."""
    w, h, left, right, top, bottom = 320, 150, 44, 44, 12, 24
    values = [v for _, v in points]
    ticks = _nice_ticks(min(values), max(values))
    lo, hi = ticks[0], ticks[-1]
    span = (hi - lo) or 1
    n = len(points)

    def x(i: int) -> float:
        return left + (w - left - right) * (i / (n - 1) if n > 1 else 0.5)

    def y(v: float) -> float:
        return top + (h - top - bottom) * (1 - (v - lo) / span)

    grid = "".join(
        f'<line x1="{left}" x2="{w - right}" y1="{y(t):.1f}" y2="{y(t):.1f}" stroke="#303030" stroke-width="1"/>'
        f'<text x="{left - 6}" y="{y(t) + 4:.1f}" text-anchor="end" fill="#9c9c9c" font-size="11" '
        f'style="font-variant-numeric:tabular-nums">{compact(t)}</text>' for t in ticks)
    path = " ".join(f"{'M' if i == 0 else 'L'}{x(i):.1f},{y(v):.1f}" for i, (_, v) in enumerate(points))
    end_x, end_y = x(n - 1), y(values[-1])
    first_day, last_day = points[0][0], points[-1][0]
    data = [{"x": round(x(i), 1), "y": round(y(v), 1), "v": f"{v:,}", "d": d} for i, (d, v) in enumerate(points)]
    return f"""<div class="chart"><div class="tip" role="status"></div>
<svg viewBox="0 0 {w} {h}" tabindex="0" role="img" aria-label="{esc(label)}: {values[-1]:,} on {esc(last_day)}"
 data-points="{esc(json.dumps(data))}">{grid}
<line x1="{left}" x2="{w - right}" y1="{h - bottom}" y2="{h - bottom}" stroke="#474747" stroke-width="1"/>
<path d="{path}" fill="none" stroke="{ACCENT}" stroke-width="2" stroke-linejoin="round" stroke-linecap="round"/>
<circle cx="{end_x:.1f}" cy="{end_y:.1f}" r="4" fill="{ACCENT}" stroke="{SURFACE}" stroke-width="2"/>
<text x="{end_x + 8:.1f}" y="{end_y + 4:.1f}" fill="#efefef" font-size="12">{compact(values[-1])}</text>
<text x="{left}" y="{h - 6}" fill="#9c9c9c" font-size="11">{esc(first_day)}</text>
<text x="{w - right}" y="{h - 6}" fill="#9c9c9c" font-size="11" text-anchor="end">{esc(last_day)}</text>
<line class="cross" x1="0" x2="0" y1="{top}" y2="{h - bottom}" stroke="#9c9c9c" stroke-width="1" style="display:none"/>
<circle class="hover-dot" r="4" fill="{ACCENT}" stroke="{SURFACE}" stroke-width="2" style="display:none"/>
</svg></div>"""


def growth(ch: Channels) -> str:
    sections = []
    table_rows: dict[str, dict[str, str]] = {}
    for column, title in ((1, "Followers"), (2, "Views")):
        charts = []
        for name in PLATFORMS:
            pts = [(d, v) for d, v in _points(ch, name, column) if v is not None]
            for d, v in pts:
                table_rows.setdefault(d, {})[f"{name}{column}"] = f"{v:,}"
            if len(pts) < 2:
                continue
            word = "Subscribers" if (name == "youtube" and column == 1) else title
            charts.append(f'<div class="box"><h3 style="margin-top:0">{LABELS[name]} · {word.lower()}</h3>'
                          f"{line_chart(pts, f'{LABELS[name]} {word.lower()}')}</div>")
        if charts:
            sections.append(f'<h3>{title}</h3><div class="multiples">{"".join(charts)}</div>')
    if not sections:
        if ch.snapshot is None:
            return ""
        return ('<h2 id="growth">Growth</h2><p class="muted">The charts start once the app has sent numbers on two '
                "different days.</p>")
    present = [n for n in PLATFORMS if n in ch.daily]
    head = "".join(f'<th class="n">{LABELS[n]} followers</th><th class="n">{LABELS[n]} views</th>' for n in present)
    body = "".join(
        f"<tr><td>{esc(d)}</td>" + "".join(
            f'<td class="n">{row.get(f"{n}1", "–")}</td><td class="n">{row.get(f"{n}2", "–")}</td>' for n in present)
        + "</tr>" for d, row in sorted(table_rows.items(), reverse=True))
    table = (f'<details><summary>Show as a table</summary><div style="overflow-x:auto"><table><tr><th>Day</th>{head}'
             f"</tr>{body}</table></div></details>")
    return f'<h2 id="growth">Growth</h2>{"".join(sections)}{table}'


def segmented(views: dict[str, int]) -> str:
    total = sum(views.values())
    if total <= 0:
        return ""
    parts = "".join(f'<i style="flex:{views[n]} 0 0;background:{COLORS[n]}" title="{LABELS[n]}: {views[n]:,}"></i>'
                    for n in PLATFORMS if views.get(n))
    return f'<div class="seg" role="img" aria-label="Views by platform">{parts}</div>'


def legend(platforms: list[str]) -> str:
    return '<div class="legend">' + "".join(
        f'<span><i style="background:{COLORS[n]}"></i>{LABELS[n]}</span>' for n in platforms) + "</div>"


def reaction_table(rows: list[Reaction], tz: int, expand: bool) -> str:
    platforms = [n for n in PLATFORMS if any(n in r.views or any(p["platform"] == n for p in r.posts) for r in rows)]
    head = "".join(f'<th class="n">{LABELS[n]}</th>' for n in platforms)
    body = []
    for r in rows:
        cells = "".join(f'<td class="n">{compact(r.views[n]) if n in r.views else "–"}</td>' for n in platforms)
        title = esc(r.title)
        if expand:
            items = "".join(
                f"<li>{LABELS.get(p['platform'], p['platform'])} · {link(p['url'], p['title'] or 'Post')} · "
                f"{when(p['posted_at'], tz)} · {compact(p['views'])} views</li>"
                for p in sorted(r.posts, key=lambda p: -(p["views"] or 0)))
            title = f'<details><summary>{title}</summary><ul class="small">{items}</ul></details>'
        body.append(f'<tr><td>{title}</td><td>{segmented(r.views)}</td>{cells}'
                    f'<td class="n"><b>{compact(r.total)}</b></td></tr>')
    return (f"{legend(platforms)}<div style=\"overflow-x:auto\"><table><tr><th>Reaction</th><th>Split</th>{head}"
            f'<th class="n">Total views</th></tr>{"".join(body)}</table></div>')


def top_reactions(ch: Channels) -> str:
    rows = [r for r in reactions(ch.posts) if r.project is not None and r.total > 0][:5]
    if not rows:
        if not ch.posts:
            return ""
        return ('<h2 id="reactions">Top reactions</h2><p class="muted">Reactions show here once you post them from '
                "the app: each post remembers the reaction it came from.</p>")
    return (f'<h2 id="reactions">Top reactions</h2>{reaction_table(rows, ch.tz, expand=False)}'
            '<p class="small"><a href="/admin/posts">Every reaction and post →</a></p>')


def bars(shares: dict[str, float], natural_order: bool = False, limit: int = 8) -> str:
    total = sum(shares.values())
    if total <= 0:
        return ""
    items = list(shares.items())
    if not natural_order:
        items.sort(key=lambda kv: -kv[1])
    items = items[:limit]
    top = max(v for _, v in items) or 1
    return '<div class="bars">' + "".join(
        f'<span>{esc(k)}</span><div class="track"><div class="fill" style="width:{100 * v / top:.1f}%"></div></div>'
        f'<span class="v">{100 * v / total:.0f}%</span>' for k, v in items) + "</div>"


def audience(ch: Channels) -> str:
    snap = ch.snapshot
    if snap is None:
        return ""
    boxes = []
    for name in PLATFORMS:
        report = snap.platforms.get(name)
        a = report.audience if report else None
        if a is None or not (a.country or a.age or a.gender):
            continue
        parts = []
        for title, shares, natural in (("Countries", a.country, False), ("Age", a.age, True),
                                       ("Gender", a.gender, False)):
            chart = bars(shares, natural_order=natural)
            if chart:
                parts.append(f"<h3>{title}</h3>{chart}")
        boxes.append(f'<div class="box"><h3 style="margin-top:0">{LABELS[name]}</h3>{"".join(parts)}</div>')
    if not boxes:
        return ""
    return f'<h2 id="audience">Audience</h2><div class="multiples">{"".join(boxes)}</div>'


def keys_and_logins(ch: Channels, now: float) -> str:
    snap = ch.snapshot
    if snap is None or not (snap.keys or snap.logins):
        return ""
    rows = []
    for k in snap.keys:
        label = esc(k.label or k.service)
        meter = ""
        if k.error:
            state = f'<span class="bad">! {esc(k.error)}</span>'
        elif k.remaining is not None or k.limit is not None:
            unit = esc(k.unit or "")
            if k.limit and k.used is not None:
                share = min(1.0, k.used / k.limit)
                meter = (f'<div class="meter{" warn" if share > 0.8 else ""}" role="img" '
                         f'aria-label="{share:.0%} used"><i style="width:{share * 100:.0f}%"></i></div>')
            left = k.remaining if k.remaining is not None else (k.limit - (k.used or 0) if k.limit else None)
            of = f" of {compact(k.limit)}" if k.limit else ""
            resets = f" · resets {when(k.resets_at, ch.tz)}" if k.resets_at else ""
            plan = f"{esc(k.plan)} · " if k.plan else ""
            money = len(k.unit or "") == 3 and (k.unit or "").isupper()  # a currency, e.g. USD
            amount = f"{left:,.2f}" if money and left is not None else compact(left)
            state = f"{plan}{amount}{of} {unit} left{resets}"
        else:
            state = "Key added"
        more = f' · {link(k.url, "billing")}' if safe_url(k.url) else ""
        rows.append(f"<tr><td>{label}</td><td>{state}{more}{meter}</td></tr>")
    for g in snap.logins:
        if g.problem:
            state = f'<span class="bad">! {esc(g.problem)}</span>'
        elif g.expires_at and not g.refreshable:
            days = (g.expires_at - now) / DAY
            soon = '<span class="bad">! ' if days < 10 else '<span class="good">✓ '
            state = ('<span class="bad">! Expired: reconnect in the app</span>' if days <= 0 else
                     f"{soon}Expires in {int(days)} day{'s' if int(days) != 1 else ''}</span>")
        else:
            state = '<span class="good">✓ Connected</span>'
        rows.append(f"<tr><td>{esc(g.label or g.service)}<br><span class=\"small\">{esc(g.name or '')}</span></td>"
                    f"<td>{state}</td></tr>")
    return f'<h2 id="keys">Keys and logins</h2><table>{"".join(rows)}</table>'


def overview(ch: Channels, now: float) -> str:
    parts = [freshness(ch, now), channel_cards(ch, now), growth(ch), top_reactions(ch), audience(ch),
             keys_and_logins(ch, now)]
    return "\n".join(p for p in parts if p)


def _thumb(p: dict[str, Any]) -> str:
    src = safe_url(p["thumb"])
    if not src:
        return '<div class="thumb"></div>'
    # Instagram's and Facebook's picture links expire: a broken one becomes a plain tile.
    return (f'<img class="thumb" src="{esc(src)}" alt="" loading="lazy" referrerpolicy="no-referrer" '
            f'onerror="this.onerror=null;this.src=\'{BLANK}\'">')


def post_rows(posts: list[dict[str, Any]], tz: int) -> str:
    rows = "".join(
        f"<tr><td>{_thumb(p)}</td><td>{LABELS.get(p['platform'], esc(p['platform']))}</td>"
        f"<td>{when(p['posted_at'], tz)}</td><td>{link(p['url'], (p['title'] or 'Post')[:90])}"
        f"{'<br><span class=small>' + esc(p['project_title']) + '</span>' if p['project_title'] and p['project_title'] != p['title'] else ''}</td>"
        f'<td class="n">{compact(p["views"])}</td><td class="n">{compact(p["likes"])}</td>'
        f'<td class="n">{compact(p["comments"])}</td><td class="n">{compact(p["shares"])}</td></tr>'
        for p in posts)
    return (f'<div style="overflow-x:auto"><table><tr><th></th><th>Platform</th><th>Posted</th><th>Post</th>'
            f'<th class="n">Views</th><th class="n">Likes</th><th class="n">Comments</th><th class="n">Shares</th>'
            f"</tr>{rows}</table></div>")


def posts_page(ch: Channels, now: float, platform: str | None, sort: str) -> str:
    parts = [freshness(ch, now)]
    if not ch.posts:
        parts.append('<p class="muted">No posts yet.</p>')
        return "\n".join(parts)
    tz = ch.tz
    parts.append(f'<h2 id="reactions">Per reaction</h2>{reaction_table(reactions(ch.posts), tz, expand=True)}')

    def href(p: str | None, s: str) -> str:
        query = {k: v for k, v in (("platform", p), ("sort", s)) if v and v != "new"}
        return "/admin/posts" + (f"?{urlencode(query)}" if query else "") + "#all"

    present = [n for n in PLATFORMS if any(p["platform"] == n for p in ch.posts)]
    filters = "".join(f'<a href="{href(n, sort)}"{" class=on" if platform == n else ""}>{LABELS[n]}</a>'
                      for n in present)
    sorts = (f'<a href="{href(platform, "new")}"{" class=on" if sort != "views" else ""}>Newest</a>'
             f'<a href="{href(platform, "views")}"{" class=on" if sort == "views" else ""}>Most views</a>')
    shown = [p for p in ch.posts if platform in (None, p["platform"])]
    if sort == "views":
        shown.sort(key=lambda p: -(p["views"] or -1))
    else:
        shown.sort(key=lambda p: -(p["posted_at"] or 0))
    parts.append(f"""<h2 id="all">All posts</h2><div class="filters">
<a href="{href(None, sort)}"{" class=on" if platform is None else ""}>All</a>{filters}</div>
<div class="filters">{sorts}</div>{post_rows(shown[:300], tz)}""")

    seen = [p for p in ch.posts if p["views"] is not None]
    if len(seen) >= 4:
        best = sorted(seen, key=lambda p: -p["views"])[:5]
        settled = [p for p in seen if p["posted_at"] and now - p["posted_at"] > 3 * DAY]
        worst = sorted(settled, key=lambda p: p["views"])[:5]
        parts.append(f"<h2>Best posts</h2>{post_rows(best, tz)}")
        if worst:
            parts.append(f'<h2>Fewest views</h2><p class="muted">Posts older than 3 days.</p>{post_rows(worst, tz)}')
    days, hours = timing(ch.posts, tz)
    if sum(n for _, n, _ in days) >= 8:
        top_day = max(days, key=lambda d: d[2])[0]
        day_rows = "".join(
            f"<tr><td>{d}{' ✓' if d == top_day else ''}</td><td class=\"n\">{n}</td><td class=\"n\">{compact(avg)}</td>"
            "</tr>" for d, n, avg in days)
        hour_rows = "".join(f'<tr><td>{h:02d}:00–{h:02d}:59</td><td class="n">{n}</td><td class="n">{compact(avg)}'
                            "</td></tr>" for h, n, avg in hours[:3])
        parts.append(f"""<h2>When to post</h2><p class="muted">Average views by when you posted, in your phone's
time. A guide only: a few posts can swing it.</p><div class="multiples"><div class="box"><table><tr><th>Day</th>
<th class="n">Posts</th><th class="n">Average views</th></tr>{day_rows}</table></div><div class="box"><table><tr>
<th>Best hours</th><th class="n">Posts</th><th class="n">Average views</th></tr>{hour_rows}</table></div></div>""")
    return "\n".join(parts)


def comments_page(ch: Channels, now: float) -> str:
    parts = [freshness(ch, now)]
    snap = ch.snapshot
    items: list[tuple[str, Comment]] = []
    if snap:
        for name, report in snap.platforms.items():
            items.extend((name, c) for c in report.comments)
    items.sort(key=lambda nc: -(nc[1].at or 0))
    if not items:
        parts.append('<p class="muted">No comments yet. Instagram, Facebook and YouTube comments show here; '
                      "TikTok and X don't share theirs with apps like this one.</p>")
        return "\n".join(parts)
    rows = []
    for name, c in items[:50]:
        on = f" on {esc(c.post_title[:80])}" if c.post_title else ""
        likes = f" · {compact(c.likes)} likes" if c.likes else ""
        reply = link(c.url, f"Reply on {LABELS[name]}") if safe_url(c.url) else ""
        rows.append(f'<div class="comment"><span class="small">{LABELS[name]} · <b>{esc(c.author or "Someone")}</b>'
                    f"{on} · {ago(now - (c.at or now))}{likes}</span><p>{esc(c.text or '')}</p>"
                    f'<span class="small">{reply}</span></div>')
    parts.append(f'<h2>Latest comments</h2>{"".join(rows)}')
    return "\n".join(parts)
