from __future__ import annotations

import time

from app.cleanup import FETCHED_GRACE, MAX_AGE, sweep
from app.config import load_settings
from app.jobs import JobManager
from app.ytdlp_service import _ProgressTracker, clean_error, height_cap


def test_token_generated_once_and_persisted(tmp_path):
    env = tmp_path / ".env"
    env.write_text("RS_PORT=9999")
    first = load_settings(env, environ={})
    assert first.token_generated and len(first.token) >= 24
    assert first.port == 9999
    second = load_settings(env, environ={})
    assert second.token == first.token and not second.token_generated
    assert load_settings(env, environ={"RS_TOKEN": "override"}).token == "override"
    assert "RS_PORT=9999\nRS_TOKEN=" in env.read_text()


def test_defaults(tmp_path):
    s = load_settings(tmp_path / ".env", environ={"RS_TOKEN": "t"})
    assert (s.host, s.port, s.max_height, s.cookies_file) == ("0.0.0.0", 8787, 1080, None)


def test_height_cap():
    assert height_cap("best", 1080) == 1080
    assert height_cap("720", 1080) == 720
    assert height_cap("1080", 720) == 720


def test_clean_error():
    assert clean_error(Exception("ERROR: [youtube] dQw4w9WgXcQ: Video unavailable")) == "Video unavailable"
    assert len(clean_error(Exception("x" * 1000))) <= 303


def test_progress_tracker_weights_video_then_audio():
    seen = []
    t = _ProgressTracker(lambda **kw: seen.append(kw))
    req = [{"format_id": "137", "vcodec": "avc1", "filesize": 900},
           {"format_id": "140", "vcodec": "none", "filesize": 100}]
    t.hook({"status": "downloading", "downloaded_bytes": 450, "total_bytes": 900,
            "info_dict": {"format_id": "137", "vcodec": "avc1", "requested_formats": req}})
    assert abs(seen[-1]["progress"] - 0.9 * 0.45) < 1e-9 and seen[-1]["stage"] == "Downloading video"
    t.hook({"status": "downloading", "downloaded_bytes": 50, "total_bytes": 100,
            "info_dict": {"format_id": "140", "vcodec": "none", "requested_formats": req}})
    assert abs(seen[-1]["progress"] - 0.9 * 0.95) < 1e-9 and seen[-1]["stage"] == "Downloading audio"
    t.hook({"status": "downloading", "downloaded_bytes": 0, "total_bytes": 900,
            "info_dict": {"format_id": "137", "vcodec": "avc1", "requested_formats": req}})
    assert seen[-1]["progress"] >= seen[-2]["progress"]  # never goes backwards
    t.pp_hook({"status": "started", "postprocessor": "Merger"})
    assert seen[-1]["status"] == "processing" and seen[-1]["stage"] == "Merging video and audio"


def test_cleanup_sweep(settings, media_dir):
    mgr = JobManager(settings, download_fn=lambda *a: media_dir / "h264_aac.mp4")
    old = mgr.submit("https://a", "best")
    fetched = mgr.submit("https://b", "best")
    fresh = mgr.submit("https://c", "best")
    deadline = time.time() + 10
    while time.time() < deadline and any(mgr.get(j.id).status != "done" for j in (old, fresh, fetched)):
        time.sleep(0.02)
    for j in (old, fetched, fresh):
        mgr.get(j.id).dir.mkdir(parents=True, exist_ok=True)
    now = time.time()
    mgr.get(old.id).created = now - MAX_AGE - 1
    mgr.get(fetched.id).fetched_at = now - FETCHED_GRACE - 1
    removed = sweep(mgr, now)
    assert set(removed) == {old.id, fetched.id}
    assert mgr.get(fresh.id) is not None and mgr.get(old.id) is None
    assert not old.dir.exists() and fresh.dir.exists()
    mgr.shutdown()


def test_banner_shows_only_a_newly_generated_token(tmp_path):
    from app.__main__ import banner
    env_file = tmp_path / ".env"
    first = load_settings(env_file=env_file, environ={})
    assert first.token in banner(first, ["http://mac.local:8787"])
    again = load_settings(env_file=env_file, environ={})
    assert again.token not in banner(again, [])
    from_env = load_settings(env_file=tmp_path / "none.env", environ={"RS_TOKEN": "s3cret-value-xyz"})
    text = banner(from_env, [])
    assert "s3cret-value-xyz" not in text and "RS_TOKEN" in text


def test_cleanup_keeps_files_at_most_two_hours(settings, media_dir):
    mgr = JobManager(settings, download_fn=lambda *a: media_dir / "h264_aac.mp4")
    early = mgr.submit("https://a", "best")
    recent = mgr.submit("https://b", "best")
    deadline = time.time() + 10
    while time.time() < deadline and any(mgr.get(j.id).status != "done" for j in (early, recent)):
        time.sleep(0.02)
    now = time.time()
    mgr.get(early.id).created = now - 2.5 * 3600
    mgr.get(recent.id).created = now - 1.5 * 3600
    assert sweep(mgr, now) == [early.id]
    mgr.shutdown()
