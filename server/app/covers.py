"""Temporary JPEGs for Instagram's cover_url. Only the random link is public."""

from __future__ import annotations

import asyncio
import secrets
import subprocess

from fastapi import HTTPException, Request
from starlette.concurrency import run_in_threadpool

MAX_BYTES = 2 * 1024 * 1024
MAX_COVERS = 16
TTL_SECONDS = 20 * 60


def _decodable(jpeg: bytes) -> bool:
    """Use the existing decoder without accepting filenames, URLs or arbitrary containers."""
    if not jpeg.startswith(b"\xff\xd8\xff") or not jpeg.endswith(b"\xff\xd9"):
        return False
    try:
        result = subprocess.run(
            ["ffmpeg", "-nostdin", "-v", "error", "-xerror", "-threads", "1",
             "-f", "mjpeg", "-protocol_whitelist", "pipe", "-max_pixels", "9000000",
             "-i", "pipe:0", "-frames:v", "1", "-f", "null", "-"],
            input=jpeg, timeout=8, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
    except (OSError, subprocess.TimeoutExpired) as err:
        raise HTTPException(503, "Cover validation unavailable") from err
    return result.returncode == 0


async def _read_jpeg(request: Request) -> bytes:
    if request.headers.get("content-type", "").partition(";")[0].strip().lower() != "image/jpeg":
        raise HTTPException(415, "Expected a JPEG cover")
    body = bytearray()
    async for chunk in request.stream():
        if len(body) + len(chunk) > MAX_BYTES:
            raise HTTPException(413, "Cover exceeds 2 MiB")
        body.extend(chunk)
    jpeg = bytes(body)
    if not await run_in_threadpool(_decodable, jpeg):
        raise HTTPException(422, "Invalid JPEG cover")
    return jpeg


class Covers:
    """One per app. All access runs on the single server event loop."""

    def __init__(self):
        self._items: dict[str, tuple[bytes, asyncio.TimerHandle]] = {}
        self._uploads = asyncio.Semaphore(2)

    async def upload(self, request: Request) -> str:
        if self._uploads.locked() or len(self._items) >= MAX_COVERS:
            raise HTTPException(503, "Cover storage busy")
        async with self._uploads:
            try:
                async with asyncio.timeout(60):
                    jpeg = await _read_jpeg(request)
            except TimeoutError as err:
                raise HTTPException(408, "Cover upload timed out") from err
            # Another upload may have filled the last slot while this one decoded.
            if len(self._items) >= MAX_COVERS:
                raise HTTPException(503, "Cover storage busy")
            key = secrets.token_hex(16)
            timer = asyncio.get_running_loop().call_later(TTL_SECONDS, self.delete, key)
            self._items[key] = (jpeg, timer)
            return key

    def get(self, key: str) -> bytes:
        item = self._items.get(key)
        if item is None or item[1].when() <= asyncio.get_running_loop().time():
            self.delete(key)
            raise HTTPException(404, "Unknown cover")
        return item[0]

    def delete(self, key: str) -> None:
        item = self._items.pop(key, None)
        if item:
            item[1].cancel()
