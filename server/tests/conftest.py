from __future__ import annotations

import shutil
import subprocess
import threading
import time
from pathlib import Path
from typing import Any

import pytest
from fastapi.testclient import TestClient

from app.config import Settings
from app.main import create_app

TOKEN = "test-token"
AUTH = {"Authorization": f"Bearer {TOKEN}"}

if not shutil.which("ffmpeg") or not shutil.which("ffprobe"):
    pytest.skip("ffmpeg/ffprobe required", allow_module_level=True)


def _ffmpeg(*args: str) -> None:
    subprocess.run(["ffmpeg", "-hide_banner", "-loglevel", "error", "-y", *args], check=True)


@pytest.fixture(scope="session")
def media_dir(tmp_path_factory) -> Path:
    d = tmp_path_factory.mktemp("media")
    src = ["-f", "lavfi", "-i", "testsrc=size=160x120:rate=15:duration=2",
           "-f", "lavfi", "-i", "sine=frequency=440:duration=2", "-shortest"]
    _ffmpeg(*src, "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "-movflags", "+faststart",
            str(d / "h264_aac.mp4"))
    _ffmpeg(*src, "-c:v", "libvpx-vp9", "-b:v", "200k", "-c:a", "libopus", str(d / "vp9_opus.webm"))
    _ffmpeg(*src, "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", str(d / "h264_aac.mkv"))
    return d


@pytest.fixture
def settings(tmp_path) -> Settings:
    return Settings(token=TOKEN, data_dir=tmp_path / "data", max_height=1080)


class FakeYDL:
    """Stand-in for yt_dlp.YoutubeDL. Configure via class attributes per test."""

    info: dict[str, Any] = {}
    error: Exception | None = None
    source_file: Path | None = None
    gate: threading.Event | None = None
    calls: list[tuple[str, bool]] = []
    params_seen: list[dict[str, Any]] = []

    def __init__(self, params: dict[str, Any]):
        self.params = params
        FakeYDL.params_seen.append(params)

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def extract_info(self, url: str, download: bool = True):
        FakeYDL.calls.append((url, download))
        if FakeYDL.error is not None:
            raise FakeYDL.error
        info = dict(FakeYDL.info)
        if not download:
            return info
        if FakeYDL.gate is not None:
            assert FakeYDL.gate.wait(10), "test gate never released"
        tmpl = self.params["outtmpl"]["default"]
        out_dir = Path(tmpl).parent
        src = FakeYDL.source_file
        assert src is not None
        target = out_dir / f"Fake_title-abc123{src.suffix}"
        shutil.copyfile(src, target)
        size = target.stat().st_size
        fmt = {"format_id": "18", "vcodec": "avc1", "title": info.get("title"), "requested_formats": []}
        for hook in self.params.get("progress_hooks", []):
            hook({"status": "downloading", "downloaded_bytes": size // 2, "total_bytes": size,
                  "info_dict": fmt, "filename": str(target)})
            hook({"status": "finished", "downloaded_bytes": size, "total_bytes": size,
                  "info_dict": fmt, "filename": str(target)})
        info["requested_downloads"] = [{"filepath": str(target)}]
        return info


@pytest.fixture
def fake_ydl(monkeypatch):
    import app.ytdlp_service as svc

    FakeYDL.info = {}
    FakeYDL.error = None
    FakeYDL.source_file = None
    FakeYDL.gate = None
    FakeYDL.calls = []
    FakeYDL.params_seen = []
    monkeypatch.setattr(svc.yt_dlp, "YoutubeDL", FakeYDL)
    return FakeYDL


@pytest.fixture
def client(settings, fake_ydl):
    app = create_app(settings, background=False)
    with TestClient(app) as c:
        yield c


def wait_for(client: TestClient, job_id: str, statuses: set[str], timeout: float = 30) -> dict:
    deadline = time.time() + timeout
    while time.time() < deadline:
        body = client.get(f"/v1/downloads/{job_id}", headers=AUTH).json()
        if body["status"] in statuses:
            return body
        time.sleep(0.05)
    raise AssertionError(f"job {job_id} never reached {statuses}: {body}")
