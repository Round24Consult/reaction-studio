from __future__ import annotations

import re
import time
from dataclasses import replace
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from app import features as feature_list
from app.admin import AdminAuth, by_platform, totals
from app.jobs import Job, JobManager
from app.main import create_app
from app.store import Store, StoreError, postgres_connector, site_of
from conftest import AUTH

PASSWORD = "correct horse battery staple"


def sqlite_store(tmp_path: Path) -> Store:
    return Store.open(None, tmp_path / "db")


def broken_store() -> Store:
    def connect():
        raise OSError("network is down")

    return Store(connect, kind="postgres", where="db.example")


@pytest.fixture
def admin_client(settings, fake_ydl):
    app = create_app(replace(settings, admin_password=PASSWORD), background=False)
    with TestClient(app) as c:
        yield c


def sign_in(client: TestClient) -> str:
    r = client.post("/admin/login", data={"password": PASSWORD}, follow_redirects=False)
    assert r.status_code == 303 and "rs_admin" in r.cookies
    page = client.get("/admin").text
    return re.search(r'name="csrf" value="([^"]+)"', page).group(1)


# --- the store ------------------------------------------------------------------------------

def test_store_keeps_switches_and_counts(tmp_path):
    store = sqlite_store(tmp_path)
    assert store.features() == {}
    store.set_features({"source.download": False, "post.x": True})
    store.set_features({"post.x": False})
    assert store.features() == {"source.download": False, "post.x": False}

    now = time.time()
    store.record("post", "tiktok", True, at=now - 40 * 86400)
    store.record("post", "tiktok", True, at=now - 10 * 86400)
    store.record("post", "tiktok", False, "too long", at=now - 3600)
    store.record("download", "youtube", True, at=now)
    counts = store.counts(now - 30 * 86400, now - 7 * 86400)
    assert counts[("post", "tiktok", True)] == [2, 1, 0]
    assert counts[("post", "tiktok", False)] == [1, 1, 1]
    assert totals(counts, "post") == [3, 2, 1]
    assert by_platform(counts, "post") == {"tiktok": {True: [2, 1, 0], False: [1, 1, 1]}}
    recent = store.recent(2)
    assert [e["kind"] for e in recent] == ["download", "post"] and recent[1]["detail"] == "too long"

    # A second store on the same file sees the same data (what a restart with a kept disk looks like).
    assert sqlite_store(tmp_path).features()["source.download"] is False


def test_store_failures_are_reported_but_never_break_counting():
    store = broken_store()
    with pytest.raises(StoreError, match="Can't reach the postgres database: network is down"):
        store.features()
    store.record("export")  # logged, not raised


def test_postgres_addresses():
    with pytest.raises(ValueError, match="postgres://"):
        postgres_connector("mysql://u:p@h/db")
    assert callable(postgres_connector("postgresql://u:p%40ss@ep-x.neon.tech/neondb?sslmode=require"))
    store = Store.open("postgres://u:p@ep-cool-1.eu-central-1.aws.neon.tech/db", Path("/nowhere"))
    assert store.kind == "postgres" and store.lasting and store.where == "ep-cool-1.eu-central-1.aws.neon.tech"


def test_sites():
    assert site_of("https://www.youtube.com/watch?v=1") == "youtube"
    assert site_of("https://youtu.be/abc") == "youtube"
    assert site_of("https://vm.tiktok.com/x") == "tiktok"
    assert site_of("https://twitter.com/a/status/1") == "x"
    assert site_of("https://fb.watch/abc") == "facebook"
    assert site_of("https://www.vimeo.com/1") == "vimeo.com"


# --- what the app reads and sends ------------------------------------------------------------

def test_features_are_public_and_default_to_on(client):
    r = client.get("/v1/features")
    assert r.status_code == 200
    body = r.json()["features"]
    assert set(body) == feature_list.KEYS and all(body.values())
    client.app.state.store.set_features({"source.download": False})
    assert client.get("/v1/features").json()["features"]["source.download"] is False


def test_features_say_so_when_the_database_is_down(settings, fake_ydl):
    with TestClient(create_app(settings, background=False, store=broken_store())) as c:
        r = c.get("/v1/features")
    assert r.status_code == 503  # the app keeps what it had instead of switching everything on


def test_events_need_the_token_and_are_counted(client):
    assert client.post("/v1/events", json={"kind": "export"}).status_code == 401
    assert client.post("/v1/events", json={"kind": "hack"}, headers=AUTH).status_code == 422
    assert client.post("/v1/events", json={"kind": "post", "platform": "x" * 41}, headers=AUTH).status_code == 422
    for body in ({"kind": "export"}, {"kind": "post", "platform": "tiktok", "ok": False, "detail": "refused"},
                 {"kind": "source", "platform": "text"}):
        assert client.post("/v1/events", json=body, headers=AUTH).status_code == 202
    client.app.state.usage.flush()
    counts = client.app.state.store.counts()
    assert counts[("export", None, True)] == [1]
    assert counts[("post", "tiktok", False)] == [1]
    assert counts[("source", "text", True)] == [1]


def test_finished_downloads_are_counted(settings, tmp_path):
    seen = []

    def download(url, quality, job_dir, _settings, report):
        if "fail" in url:
            raise RuntimeError("boom")
        job_dir.mkdir(parents=True, exist_ok=True)
        out = job_dir / "v.mp4"
        out.write_bytes(b"x" * 10)
        return out

    manager = JobManager(settings, download, on_finish=lambda job, ok: seen.append((job.url, ok, job.error)))
    manager.submit("https://youtu.be/ok", "best")
    manager.submit("https://youtu.be/fail", "best")
    deadline = time.time() + 5
    while len(seen) < 2 and time.time() < deadline:
        time.sleep(0.02)
    manager.shutdown()
    assert sorted(seen) == [("https://youtu.be/fail", False, "boom"), ("https://youtu.be/ok", True, None)]


# --- the dashboard -----------------------------------------------------------------------------

def test_dashboard_is_off_without_a_password(client):
    r = client.get("/admin")
    assert r.status_code == 503 and "RS_ADMIN_PASSWORD" in r.text
    assert client.post("/admin/login", data={"password": ""}).status_code == 404


def test_sign_in(admin_client):
    page = admin_client.get("/admin").text
    assert 'type="password"' in page and "App features" not in page
    r = admin_client.post("/admin/login", data={"password": "nope"})
    assert "Wrong password" in r.text and "rs_admin" not in admin_client.cookies
    sign_in(admin_client)
    page = admin_client.get("/admin").text
    assert "App features" in page and "Files on the server" in page and "Download from a link" in page
    assert "wipes on every restart" in page  # no Postgres in tests


def test_too_many_wrong_passwords_lock_sign_in(admin_client):
    for _ in range(5):
        admin_client.post("/admin/login", data={"password": "nope"})
    r = admin_client.post("/admin/login", data={"password": PASSWORD})
    assert "Too many wrong passwords" in r.text and "rs_admin" not in admin_client.cookies


def test_switching_features_off_and_on(admin_client):
    csrf = sign_in(admin_client)
    on = [k for k in feature_list.KEYS if k not in ("source.download", "post.tiktok")]
    r = admin_client.post("/admin/features", data={"csrf": csrf, "on": on})
    assert "Saved" in r.text
    features = admin_client.get("/v1/features").json()["features"]
    assert features["source.download"] is False and features["post.tiktok"] is False
    assert features["source.text"] is True
    page = admin_client.get("/admin").text
    assert 'value="source.download" onchange' in page  # shown unticked
    assert 'value="source.text" checked' in page

    admin_client.post("/admin/features", data={"csrf": csrf, "on": list(feature_list.KEYS)})
    assert all(admin_client.get("/v1/features").json()["features"].values())


def test_mac_publishing_switches_are_independent_of_each_other_and_platforms(admin_client):
    csrf = sign_in(admin_client)
    switches = {
        "queue.enabled": "Publishing queue",
        "queue.schedule": "Scheduled publishing",
        "queue.calendar": "Calendar view",
        "queue.archive": "Archive after posting",
    }
    page = admin_client.get("/admin").text
    assert "<h3>Mac publishing queue</h3>" in page
    for key, label in switches.items():
        assert f'value="{key}" checked onchange="this.form.submit()">{label}</label>' in page

    for off in [*switches, "post.youtube"]:
        data = {"csrf": csrf, "on": list(feature_list.KEYS - {off})}
        saved = admin_client.post("/admin/features", data=data)
        assert f'value="{off}" onchange' in saved.text
        flags = admin_client.get("/v1/features").json()["features"]
        assert {key for key, enabled in flags.items() if not enabled} == {off}


def test_changes_need_the_sign_in_and_the_form_token(admin_client):
    assert admin_client.post("/admin/features", data={"on": []}).status_code == 401
    sign_in(admin_client)
    assert admin_client.post("/admin/features", data={"csrf": "forged", "on": []}).status_code == 403
    assert all(admin_client.get("/v1/features").json()["features"].values())


def test_deleting_files(admin_client, settings):
    manager: JobManager = admin_client.app.state.jobs
    jobs = []
    for name in ("a", "b"):
        # Finished downloads, put straight into the table so no download runs.
        job = Job(id=f"job{name}", url=f"https://youtu.be/{name}", quality="best",
                  dir=settings.jobs_dir / f"job{name}", status="done", title=f"Video {name}")
        job.dir.mkdir(parents=True, exist_ok=True)
        (job.dir / "v.mp4").write_bytes(b"x" * 2048)
        manager._jobs[job.id] = job
        jobs.append(job)
    csrf = sign_in(admin_client)
    page = admin_client.get("/admin").text
    assert "Video a" in page and "Video b" in page and "2.0 KB" in page

    r = admin_client.post(f"/admin/files/{jobs[0].id}/delete", data={"csrf": csrf})
    assert "File deleted" in r.text and "Video a" not in r.text and not jobs[0].dir.exists()
    r = admin_client.post("/admin/files/clear", data={"csrf": csrf})
    assert "No files on the server" in r.text and not jobs[1].dir.exists()


def test_dashboard_shows_usage(admin_client):
    store: Store = admin_client.app.state.store
    for platform, ok in (("tiktok", True), ("tiktok", False), ("youtube", True)):
        store.record("post", platform, ok)
    store.record("export")
    sign_in(admin_client)
    page = admin_client.get("/admin").text
    assert "Posts by platform" in page and "TikTok" in page and "(1 failed)" in page
    assert "Recent activity" in page


def test_sign_out(admin_client):
    csrf = sign_in(admin_client)
    admin_client.post("/admin/logout", data={"csrf": csrf})
    assert 'type="password"' in admin_client.get("/admin").text


def test_sessions():
    auth = AdminAuth("pw", "token")
    cookie = auth.new_session(now=1000)
    assert auth.valid(cookie, now=1001)
    assert not auth.valid(cookie, now=1000 + 13 * 3600)  # expired
    assert not auth.valid(cookie.replace(cookie[-1], "0" if cookie[-1] != "0" else "1"), now=1001)
    assert not AdminAuth("other", "token").valid(cookie, now=1001)  # a new password signs everyone out
    assert not AdminAuth("", "token").valid(cookie, now=1001)
