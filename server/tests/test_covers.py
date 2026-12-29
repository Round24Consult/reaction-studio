from __future__ import annotations

import re
import subprocess
from concurrent.futures import ThreadPoolExecutor

import pytest

from app import covers
from conftest import AUTH

URL = "/v1/social/covers"
HEADERS = {**AUTH, "Content-Type": "image/jpeg"}


@pytest.fixture(scope="module")
def jpeg():
    return subprocess.check_output([
        "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=red:size=64x64",
        "-frames:v", "1", "-f", "mjpeg", "pipe:1",
    ])


def upload(client, jpeg):
    reply = client.post(URL, content=jpeg, headers=HEADERS)
    assert reply.status_code == 201
    assert reply.headers["cache-control"] == "no-store"
    key = reply.json()["id"]
    assert re.fullmatch("[a-f0-9]{32}", key)
    return f"{URL}/{key}"


def test_public_image_private_changes(client, jpeg):
    assert client.post(URL, content=jpeg).status_code == 401
    key = upload(client, jpeg)
    other = upload(client, jpeg)
    assert key != other
    assert client.get(key).status_code == 405
    assert client.get(f"{URL}/unknown.jpg").status_code == 404
    assert client.get(f"{URL}/..%2Fapp%2Fmain.py.jpg").status_code == 404
    assert client.delete(key).status_code == 401
    for method in ("HEAD", "GET", "GET"):
        reply = client.request(method, key + ".jpg")
        assert reply.status_code == 200
        assert reply.content == (jpeg if method == "GET" else b"")
        assert reply.headers["content-type"] == "image/jpeg"
        assert reply.headers["content-length"] == str(len(jpeg))
        assert reply.headers["cache-control"] == "no-store"
        assert reply.headers["x-content-type-options"] == "nosniff"
    assert client.delete(key, headers=AUTH).status_code == 204
    assert client.get(key + ".jpg").status_code == 404
    assert client.get(other + ".jpg").content == jpeg


def test_reject_non_jpegs_and_bound_chunked_uploads(client, jpeg):
    assert client.post(URL, content=jpeg, headers=AUTH).status_code == 415
    for bad in (b"", b"<script>", jpeg[:-2], b"\xff\xd8\xffnot a jpeg\xff\xd9"):
        assert client.post(URL, content=bad, headers=HEADERS).status_code == 422
    too_big = iter([b"x" * covers.MAX_BYTES, b"x"])
    assert client.post(URL, content=too_big, headers=HEADERS).status_code == 413


@pytest.mark.parametrize("feature", ["post.covers", "post.instagram"])
def test_switch_stops_new_uploads_but_allows_cleanup(client, jpeg, feature):
    assert client.get("/v1/features").json()["features"][feature] is True
    key = upload(client, jpeg)
    client.app.state.store.set_features({feature: False})
    assert client.post(URL, content=jpeg, headers=HEADERS).status_code == 403
    assert client.delete(key, headers=AUTH).status_code == 204


def test_expiry_removes_unfetched_covers(client, jpeg, monkeypatch):
    monkeypatch.setattr(covers, "MAX_COVERS", 1)
    monkeypatch.setattr(covers, "TTL_SECONDS", 0)
    key = upload(client, jpeg)
    # Even with no fetch, the slot is available for another upload immediately.
    monkeypatch.setattr(covers, "TTL_SECONDS", 1200)
    other = upload(client, jpeg)
    assert client.get(key + ".jpg").status_code == 404
    assert client.get(other + ".jpg").content == jpeg


def test_concurrent_uploads_respect_capacity(client, jpeg, monkeypatch):
    monkeypatch.setattr(covers, "MAX_COVERS", 1)
    with ThreadPoolExecutor(max_workers=2) as pool:
        replies = list(pool.map(lambda _: client.post(URL, content=jpeg, headers=HEADERS), range(2)))
    assert sorted(reply.status_code for reply in replies) == [201, 503]
    key = next(reply.json()["id"] for reply in replies if reply.status_code == 201)
    assert client.get(f"{URL}/{key}.jpg").content == jpeg
    assert client.delete(f"{URL}/{key}", headers=AUTH).status_code == 204
    upload(client, jpeg)
