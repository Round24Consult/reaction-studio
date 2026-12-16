from __future__ import annotations

import json
import re
import time
from dataclasses import replace
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from app import channels
from app.channels import Snapshot, change, compact, local_day, reactions, safe_url, timing
from app.main import create_app
from app.store import Store
from conftest import AUTH

PASSWORD = "correct horse battery staple"
NOW = 1_800_000_000.0  # a fixed moment, so days and weekdays don't depend on when the tests run


def sqlite_store(tmp_path: Path) -> Store:
    return Store.open(None, tmp_path / "db")


def snapshot(**overrides) -> dict:
    body = {
        "version": 1,
        "taken_at": NOW,
        "tz_offset_min": 60,
        "platforms": {
            "instagram": {
                "account": {"name": "@me", "followers": 1200, "posts": 40, "views_28d": 50000},
                "posts": [
                    {"id": "ig1", "url": "https://instagram.com/p/1", "thumb": "https://cdn.example/1.jpg",
                     "title": "First reel", "kind": "reel", "at": NOW - 5 * 86400, "views": 9000, "likes": 300,
                     "comments": 12, "shares": 4, "saves": 9, "reach": 7000, "watch_sec": 6.5},
                    {"id": "ig2", "title": "Second", "at": NOW - 86400, "views": 1000, "likes": 50},
                ],
                "audience": {"country": {"NG": 600, "GB": 200, "US": 200}, "age": {"18-24": 40, "25-34": 60},
                             "gender": {"F": 45, "M": 55}},
                "comments": [{"id": "c1", "post_id": "ig1", "post_title": "First reel", "author": "fan",
                              "text": "Great one", "at": NOW - 3600, "likes": 2,
                              "url": "https://instagram.com/p/1"}],
            },
            "youtube": {
                "account": {"name": "My channel", "followers": 300, "views": 120000, "posts": 25},
                "posts": [{"id": "yt1", "url": "https://youtu.be/yt1", "title": "Short one", "at": NOW - 5 * 86400,
                           "views": 4000, "likes": 100, "comments": 8, "minutes": 210.5, "watch_sec": 21}],
            },
            "x": {"error": "X needs API credits: add some in the X developer console.", "needs_reconnect": False},
        },
        "keys": [{"service": "elevenlabs", "label": "ElevenLabs", "plan": "creator", "used": 20000,
                  "limit": 100000, "unit": "characters", "resets_at": NOW + 10 * 86400},
                 {"service": "fal", "label": "fal.ai", "remaining": 12.5, "unit": "USD"}],
        "logins": [{"service": "meta", "label": "Instagram & Facebook", "name": "Page · @me"}],
        "links": [{"platform": "instagram", "id": "ig1", "project": "p1", "title": "Reacting to the final"},
                  {"platform": "youtube", "id": "yt1", "project": "p1", "title": "Reacting to the final"}],
    }
    body.update(overrides)
    return body


# --- the snapshot and storing ------------------------------------------------------------------

def test_snapshot_rules():
    Snapshot.model_validate(snapshot())
    for bad in (
        snapshot(platforms={"myspace": {}}),
        snapshot(platforms={"instagram": {"posts": [{"id": "1", "views": -3}]}}),
        snapshot(platforms={"instagram": {"posts": [{"id": ""}]}}),
        snapshot(tz_offset_min=5000),
        snapshot(links=[{"platform": "youtube", "id": "x", "project": "p" * 121}]),
    ):
        with pytest.raises(Exception):
            Snapshot.model_validate(bad)


def test_save_keeps_posts_days_and_links(tmp_path):
    store = sqlite_store(tmp_path)
    channels.save(store, Snapshot.model_validate(snapshot()), now=NOW)
    ch = channels.load(store, NOW)
    assert ch.snapshot is not None and ch.received == NOW
    day = local_day(NOW, 60)
    assert ch.daily["instagram"] == [(day, 1200, 10000, 40)]  # views: the posts' sum, as Instagram has no total
    assert ch.daily["youtube"] == [(day, 300, 120000, 25)]  # YouTube's own lifetime total
    assert "x" not in ch.daily  # no numbers came, so no day row
    by_id = {p["post_id"]: p for p in ch.posts}
    assert by_id["ig1"]["project"] == "p1" and by_id["ig2"]["project"] is None
    assert by_id["yt1"]["minutes"] == 210.5

    # A later read without insights keeps the last-known views; a later link claims an old post.
    later = snapshot(taken_at=NOW + 3600, links=[{"platform": "instagram", "id": "ig2", "project": "p2",
                                                  "title": "Another"}])
    later["platforms"] = {"instagram": {"account": {"followers": 1210},
                                        "posts": [{"id": "ig1", "title": "First reel", "likes": 310}]}}
    channels.save(store, Snapshot.model_validate(later), now=NOW + 3600)
    ch = channels.load(store, NOW + 3600)
    by_id = {p["post_id"]: p for p in ch.posts}
    assert by_id["ig1"]["views"] == 9000 and by_id["ig1"]["likes"] == 310 and by_id["ig1"]["project"] == "p1"
    assert by_id["ig2"]["project"] == "p2" and by_id["ig2"]["project_title"] == "Another"
    assert ch.daily["instagram"] == [(day, 1210, 10000, 40)]  # same day: the row moves on, gaps keep old values


def test_only_the_last_three_snapshots_are_kept(tmp_path):
    store = sqlite_store(tmp_path)
    for i in range(5):
        channels.save(store, Snapshot.model_validate(snapshot(taken_at=NOW + i)), now=NOW + i)
    rows = store.read_many([("SELECT at FROM stat_snapshots ORDER BY at", ())])[0]
    assert [r[0] for r in rows] == [NOW + 2, NOW + 3, NOW + 4]
    assert channels.load(store, NOW + 4).snapshot.taken_at == NOW + 4


def test_upsert_makes_one_statement_per_chunk():
    statements = Store.upsert("t", ("k", "a", "b"), ("k",), [(i, i, None) for i in range(5)], keep=("b",), chunk=2)
    assert len(statements) == 3
    sql, params = statements[0]
    assert sql.count("(?, ?, ?)") == 2 and len(params) == 6
    assert "a = excluded.a" in sql and "b = COALESCE(excluded.b, t.b)" in sql


# --- figures ------------------------------------------------------------------------------------

def test_compact_and_change():
    assert [compact(n) for n in (None, 7, 1284, 9999, 12_900, 4_200_000)] == ["–", "7", "1,284", "9,999", "12.9K",
                                                                               "4.2M"]
    points = [("2026-12-01", 100), ("2026-12-09", 130), ("2026-12-16", 150)]
    assert change(points, 7, "2026-12-16") == 20
    assert change(points, 30, "2026-12-16") == 50  # nothing that old: from the first value
    assert change([("2026-12-16", 150)], 7, "2026-12-16") is None


def test_reactions_and_timing():
    posts = [
        {"platform": "instagram", "project": "p1", "project_title": "Final", "views": 100, "posted_at": NOW},
        {"platform": "youtube", "project": "p1", "project_title": "Final", "views": 50, "posted_at": NOW},
        {"platform": "x", "project": "p2", "project_title": "Other", "views": 500, "posted_at": NOW},
        {"platform": "tiktok", "project": None, "project_title": None, "views": 7, "posted_at": NOW},
    ]
    groups = reactions(posts)
    assert [(g.title, g.total) for g in groups] == [("Other", 500), ("Final", 150), ("Not linked to a reaction", 7)]
    assert groups[1].views == {"instagram": 100, "youtube": 50}
    days, hours = timing(posts, 60)
    assert sum(n for _, n, _ in days) == 4 and hours[0][1] == 4


def test_only_web_addresses_are_linked():
    assert safe_url("https://a.example/x") == "https://a.example/x"
    assert safe_url("javascript:alert(1)") is None and safe_url("data:text/html,hi") is None and safe_url("") is None


# --- the endpoint and the pages -----------------------------------------------------------------

@pytest.fixture
def admin_client(settings, fake_ydl):
    app = create_app(replace(settings, admin_password=PASSWORD), background=False)
    with TestClient(app) as c:
        yield c


def sign_in(client: TestClient) -> None:
    assert client.post("/admin/login", data={"password": PASSWORD}, follow_redirects=False).status_code == 303


def send(client: TestClient, body: dict) -> None:
    assert client.post("/v1/stats", json=body, headers=AUTH).status_code == 202
    client.app.state.usage.flush()


def test_stats_need_the_token_and_good_numbers(admin_client):
    assert admin_client.post("/v1/stats", json=snapshot()).status_code == 401
    bad = admin_client.post("/v1/stats", json=snapshot(platforms={"instagram": {"posts": [{"id": "1", "views": -1}]}}),
                            headers=AUTH)
    assert bad.status_code == 422 and "views" in bad.json()["detail"]
    huge = admin_client.post("/v1/stats", content=b"{" + b" " * (channels.MAX_BODY + 10) + b"}",
                             headers={**AUTH, "content-type": "application/json"})
    assert huge.status_code == 413
    send(admin_client, snapshot())
    assert admin_client.app.state.store.read_many([("SELECT COUNT(*) FROM stat_posts", ())])[0][0][0] == 3


def test_pages_need_sign_in(admin_client):
    for path in ("/admin/posts", "/admin/comments"):
        r = admin_client.get(path, follow_redirects=False)
        assert r.status_code == 303 and r.headers["location"] == "/admin"


def test_overview_posts_and_comments_show_the_numbers(admin_client):
    sign_in(admin_client)
    assert "No channel numbers yet" in admin_client.get("/admin").text
    taken = time.time() - 600
    first = snapshot(taken_at=taken - 2 * 86400)
    send(admin_client, first)
    # The second day's numbers, sent as if two days later.
    channels.save(admin_client.app.state.store, Snapshot.model_validate(snapshot(taken_at=taken)), now=time.time())
    page = admin_client.get("/admin").text
    assert "Your channels" in page and "1,200" in page and "X needs API credits" in page
    assert 'class="chart"' in page and "data-points" in page  # growth charts from two days
    assert "Reacting to the final" in page and "13K" in page  # top reaction: 9,000 + 4,000 views
    assert "NG" in page and "60%" in page  # audience
    assert "80K of 100K characters left" in page and "12.50 USD left" in page
    assert "read 10 min ago" in page

    posts = admin_client.get("/admin/posts").text
    assert "First reel" in posts and "Not linked to a reaction" in posts and "Short one" in posts
    only_yt = admin_client.get("/admin/posts?platform=youtube").text
    listed = only_yt.split('id="all"')[1]
    assert "Short one" in listed and "Second" not in listed
    comments = admin_client.get("/admin/comments").text
    assert "Great one" in comments and "Reply on Instagram" in comments


def test_old_numbers_are_flagged_and_hostile_text_is_escaped(admin_client):
    sign_in(admin_client)
    body = snapshot(taken_at=time.time() - 3 * 86400)
    body["platforms"]["instagram"]["posts"][0].update(
        title='<script>alert("x")</script>', url="javascript:alert(1)", thumb='" onload="alert(1)')
    body["platforms"]["instagram"]["comments"][0]["text"] = "<img src=x onerror=alert(1)>"
    send(admin_client, body)
    page = admin_client.get("/admin").text
    assert "over a day old" in page
    posts = admin_client.get("/admin/posts").text
    assert "<script>alert" not in posts and "&lt;script&gt;" in posts
    assert "javascript:alert" not in posts and 'onload="alert' not in posts
    comments = admin_client.get("/admin/comments").text
    assert "<img src=x" not in comments and "&lt;img src=x" in comments


def test_chart_points_are_json_in_an_attribute(admin_client):
    sign_in(admin_client)
    store = admin_client.app.state.store
    for i, followers in enumerate((100, 110, 125)):
        body = snapshot(taken_at=time.time() - (2 - i) * 86400)
        body["platforms"] = {"youtube": {"account": {"followers": followers, "views": 1000 + i}}}
        channels.save(store, Snapshot.model_validate(body), now=time.time())
    page = admin_client.get("/admin").text
    raw = re.search(r'aria-label="YouTube subscribers: 125 on [^"]+"\s+data-points="([^"]+)"', page).group(1)
    points = json.loads(raw.replace("&quot;", '"'))
    assert [p["v"] for p in points] == ["100", "110", "125"]
