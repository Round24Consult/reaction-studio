from __future__ import annotations

import threading

import pytest
from yt_dlp.utils import DownloadError

from conftest import AUTH, wait_for


def yt_info(**over):
    info = {
        "extractor_key": "Youtube",
        "webpage_url": "https://www.youtube.com/watch?v=abc123",
        "title": "Me at the zoo",
        "uploader": "jawed",
        "duration": 19,
        "thumbnail": "https://i.ytimg.com/vi/abc123/hq.jpg",
        "width": 1920,
        "height": 1080,
        "formats": [
            {"format_id": "a", "vcodec": "none", "acodec": "mp4a"},
            *({"format_id": str(h), "vcodec": "avc1", "width": h * 16 // 9, "height": h}
              for h in (144, 240, 360, 480, 720, 1080, 1440, 2160)),
        ],
    }
    info.update(over)
    return info


# --- auth / health ---------------------------------------------------------------------------

def test_health_needs_no_token(client):
    r = client.get("/v1/health")
    assert r.status_code == 200
    body = r.json()
    assert body["ok"] is True and body["ffmpeg"] is True
    assert isinstance(body["yt_dlp"], str) and body["yt_dlp"]
    assert body["js_runtime"] in ("deno", "node", None)


@pytest.mark.parametrize("headers", [{}, {"Authorization": "Bearer nope"}, {"Authorization": "test-token"},
                                     {"Authorization": "Basic test-token"}])
def test_routes_reject_missing_or_wrong_token(client, headers):
    for method, path, body in [("post", "/v1/resolve", {"url": "https://x.com/a"}),
                               ("post", "/v1/downloads", {"url": "https://x.com/a"}),
                               ("get", "/v1/downloads/abc", None),
                               ("get", "/v1/downloads/abc/file", None),
                               ("delete", "/v1/downloads/abc", None)]:
        r = getattr(client, method)(path, headers=headers, **({"json": body} if body else {}))
        assert r.status_code == 401, (method, path)
        assert "detail" in r.json()


def test_correct_token_is_accepted(client, fake_ydl):
    fake_ydl.info = yt_info()
    r = client.post("/v1/resolve", json={"url": "https://www.youtube.com/watch?v=abc123"}, headers=AUTH)
    assert r.status_code == 200


# --- resolve ----------------------------------------------------------------------------------

def test_resolve_shapes_landscape_youtube(client, fake_ydl):
    fake_ydl.info = yt_info()
    r = client.post("/v1/resolve", json={"url": "https://youtu.be/abc123"}, headers=AUTH)
    body = r.json()
    assert body == {
        "url": "https://www.youtube.com/watch?v=abc123",
        "title": "Me at the zoo",
        "uploader": "jawed",
        "platform": "YouTube",
        "duration": 19.0,
        "thumbnail": "https://i.ytimg.com/vi/abc123/hq.jpg",
        "width": 1920,
        "height": 1080,
        "is_short": False,
        "qualities": [
            {"id": "best", "label": "Best (1080p)", "height": 1080},
            {"id": "720", "label": "720p", "height": 720},
            {"id": "480", "label": "480p", "height": 480},
            {"id": "360", "label": "360p", "height": 360},
        ],
    }
    # resolve asks yt-dlp for metadata only, with the H.264-first sort capped at 1080
    params = fake_ydl.params_seen[-1]
    assert params["skip_download"] is True
    assert params["format_sort"][0] == "res:1080"
    assert fake_ydl.calls == [("https://youtu.be/abc123", False)]


def test_resolve_vertical_short_uses_short_side_for_quality(client, fake_ydl):
    fake_ydl.info = yt_info(
        webpage_url="https://www.youtube.com/shorts/xyz", width=1080, height=1920, duration=42,
        formats=[{"format_id": "v1", "vcodec": "avc1", "width": 1080, "height": 1920},
                 {"format_id": "v2", "vcodec": "avc1", "width": 720, "height": 1280},
                 {"format_id": "v3", "vcodec": "vp9", "width": 2160, "height": 3840}])
    body = client.post("/v1/resolve", json={"url": "https://www.youtube.com/shorts/xyz"}, headers=AUTH).json()
    assert body["is_short"] is True
    assert body["qualities"] == [{"id": "best", "label": "Best (1080p)", "height": 1080},
                                 {"id": "720", "label": "720p", "height": 720}]


def test_resolve_best_label_shows_real_capped_height(client, fake_ydl):
    fake_ydl.info = yt_info(width=854, height=480, formats=[
        {"format_id": "a", "vcodec": "avc1", "width": 854, "height": 480},
        {"format_id": "b", "vcodec": "avc1", "width": 640, "height": 360}])
    body = client.post("/v1/resolve", json={"url": "https://example.com/v"}, headers=AUTH).json()
    assert body["qualities"] == [{"id": "best", "label": "Best (480p)", "height": 480},
                                 {"id": "360", "label": "360p", "height": 360}]


@pytest.mark.parametrize("key,expected", [
    ("Youtube", "YouTube"), ("YoutubeTab", "YouTube"), ("TikTok", "TikTok"), ("Instagram", "Instagram"),
    ("Facebook", "Facebook"), ("FacebookReel", "Facebook"), ("Twitter", "X"), ("Vimeo", "Vimeo"),
])
def test_platform_mapping(client, fake_ydl, key, expected):
    fake_ydl.info = yt_info(extractor_key=key)
    body = client.post("/v1/resolve", json={"url": f"https://example.com/{key}"}, headers=AUTH).json()
    assert body["platform"] == expected


@pytest.mark.parametrize("url,over,expected", [
    ("https://www.instagram.com/reel/C1/", {"extractor_key": "Instagram"}, True),
    ("https://www.facebook.com/reels/123", {"extractor_key": "Facebook"}, True),
    ("https://www.tiktok.com/@a/video/1", {"extractor_key": "TikTok"}, True),
    ("https://x.com/a/status/1", {"extractor_key": "Twitter", "width": 720, "height": 1280, "duration": 30}, True),
    ("https://x.com/a/status/2", {"extractor_key": "Twitter", "width": 720, "height": 1280, "duration": 600}, False),
    ("https://x.com/a/status/3", {"extractor_key": "Twitter", "width": 1280, "height": 720, "duration": 30}, False),
])
def test_is_short_rules(client, fake_ydl, url, over, expected):
    fake_ydl.info = yt_info(webpage_url=url, **over)
    body = client.post("/v1/resolve", json={"url": url}, headers=AUTH).json()
    assert body["is_short"] is expected


def test_resolve_takes_first_playlist_entry(client, fake_ydl):
    fake_ydl.info = {"_type": "playlist", "entries": [yt_info(title="first"), yt_info(title="second")]}
    body = client.post("/v1/resolve", json={"url": "https://x.com/a/status/9"}, headers=AUTH).json()
    assert body["title"] == "first"


@pytest.mark.parametrize("url", ["ftp://example.com/v.mp4", "hello", "", "https://", "file:///etc/passwd"])
def test_resolve_rejects_non_http_urls(client, url):
    r = client.post("/v1/resolve", json={"url": url}, headers=AUTH)
    assert r.status_code == 400
    assert r.json()["detail"]


def test_resolve_extractor_error_is_502_with_readable_message(client, fake_ydl):
    fake_ydl.error = DownloadError("ERROR: [instagram] C1: Requested content is not available")
    r = client.post("/v1/resolve", json={"url": "https://www.instagram.com/reel/C1/"}, headers=AUTH)
    assert r.status_code == 502
    assert r.json()["detail"] == "Requested content is not available"


def test_resolve_is_cached(client, fake_ydl):
    fake_ydl.info = yt_info()
    for _ in range(3):
        assert client.post("/v1/resolve", json={"url": "https://youtu.be/c"}, headers=AUTH).status_code == 200
    assert len(fake_ydl.calls) == 1


# --- downloads --------------------------------------------------------------------------------

def test_download_lifecycle(client, fake_ydl, media_dir):
    fake_ydl.info = yt_info(title="Fake title")
    fake_ydl.source_file = media_dir / "h264_aac.mp4"
    fake_ydl.gate = threading.Event()

    r = client.post("/v1/downloads", json={"url": "https://youtu.be/abc123", "quality": "720"}, headers=AUTH)
    assert r.status_code == 202
    body = r.json()
    assert set(body) == {"id", "status"} and body["status"] == "queued"
    job_id = body["id"]

    status = client.get(f"/v1/downloads/{job_id}", headers=AUTH).json()
    assert set(status) == {"id", "status", "progress", "stage", "title", "filename", "filesize", "error"}
    assert status["status"] in ("queued", "downloading")
    assert client.get(f"/v1/downloads/{job_id}/file", headers=AUTH).status_code == 409

    fake_ydl.gate.set()
    done = wait_for(client, job_id, {"done", "error"})
    assert done["status"] == "done", done
    assert done["progress"] == 1.0 and done["error"] is None
    assert done["title"] == "Fake title"
    assert done["filename"].endswith(".mp4")
    expected = (media_dir / "h264_aac.mp4").read_bytes()
    assert done["filesize"] == len(expected)

    # quality 720 -> sort capped at 720, H.264/AAC preferred, merged to mp4
    params = fake_ydl.params_seen[-1]
    assert params["format_sort"] == ["res:720", "+codec:avc:m4a", "ext:mp4:m4a"]
    assert params["merge_output_format"] == "mp4" and params["noplaylist"] is True

    r = client.get(f"/v1/downloads/{job_id}/file", headers=AUTH)
    assert r.status_code == 200
    assert r.headers["content-type"] == "video/mp4"
    assert int(r.headers["content-length"]) == len(expected)
    assert done["filename"] in r.headers["content-disposition"]
    assert r.content == expected

    assert client.delete(f"/v1/downloads/{job_id}", headers=AUTH).status_code == 204
    assert client.get(f"/v1/downloads/{job_id}", headers=AUTH).status_code == 404
    assert client.get(f"/v1/downloads/{job_id}/file", headers=AUTH).status_code == 404


def test_download_converts_vp9_to_h264(client, fake_ydl, media_dir):
    fake_ydl.info = yt_info(title="Fake title")
    fake_ydl.source_file = media_dir / "vp9_opus.webm"
    job_id = client.post("/v1/downloads", json={"url": "https://youtu.be/v"}, headers=AUTH).json()["id"]
    done = wait_for(client, job_id, {"done", "error"}, timeout=60)
    assert done["status"] == "done", done
    assert done["filename"].endswith(".mp4")


def test_download_error_reported_on_job(client, fake_ydl):
    fake_ydl.error = DownloadError("ERROR: [youtube] abc: Video unavailable")
    job_id = client.post("/v1/downloads", json={"url": "https://youtu.be/abc"}, headers=AUTH).json()["id"]
    body = wait_for(client, job_id, {"done", "error"})
    assert body["status"] == "error" and body["error"] == "Video unavailable"
    assert client.get(f"/v1/downloads/{job_id}/file", headers=AUTH).status_code == 409


def test_download_rejects_bad_input(client):
    assert client.post("/v1/downloads", json={"url": "nope"}, headers=AUTH).status_code == 400
    r = client.post("/v1/downloads", json={"url": "https://youtu.be/a", "quality": "4k"}, headers=AUTH)
    assert r.status_code == 422


def test_unknown_job_404s(client):
    assert client.get("/v1/downloads/missing", headers=AUTH).status_code == 404
    assert client.get("/v1/downloads/missing/file", headers=AUTH).status_code == 404
    assert client.delete("/v1/downloads/missing", headers=AUTH).status_code == 404


def test_transient_network_error_is_retried(client, fake_ydl, monkeypatch):
    import app.ytdlp_service as svc

    monkeypatch.setattr(svc.time, "sleep", lambda s: None)
    fake_ydl.info = yt_info()
    real = fake_ydl.extract_info
    failures = iter([DownloadError("ERROR: [TikTok] 1: Unable to download webpage: Connection timed out")])

    def flaky(self, url, download=True):
        err = next(failures, None)
        if err:
            fake_ydl.calls.append((url, download))
            raise err
        return real(self, url, download)

    monkeypatch.setattr(fake_ydl, "extract_info", flaky)
    r = client.post("/v1/resolve", json={"url": "https://www.tiktok.com/@a/video/1"}, headers=AUTH)
    assert r.status_code == 200
    assert len(fake_ydl.calls) == 2


def test_permanent_error_is_not_retried(client, fake_ydl):
    fake_ydl.error = DownloadError("ERROR: [youtube] abc: Private video")
    assert client.post("/v1/resolve", json={"url": "https://youtu.be/p"}, headers=AUTH).status_code == 502
    assert len(fake_ydl.calls) == 1
