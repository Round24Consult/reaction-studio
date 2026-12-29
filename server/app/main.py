"""FastAPI app: /v1/health, /v1/resolve, /v1/downloads, /v1/social, /v1/features, /v1/events,
/v1/stats, the login redirect and the admin dashboard."""

from __future__ import annotations

import hmac
import logging
import shutil
import time
from concurrent.futures import ThreadPoolExecutor
from contextlib import asynccontextmanager
from typing import Literal

import yt_dlp
from fastapi import APIRouter, Depends, FastAPI, Header, HTTPException, Request, Response, status
from fastapi.responses import FileResponse, HTMLResponse, PlainTextResponse, RedirectResponse
from pydantic import BaseModel, Field, ValidationError

from . import channels
from . import features as feature_list
from .admin import AdminAuth, ServerFacts, build_router
from .cleanup import CleanupThread, wipe_orphans
from .config import Settings, ensure_tool_path, load_settings
from .covers import Covers
from .jobs import DownloadFn, JobManager
from .legal import HOME, PRIVACY, TERMS
from .media import have_ffmpeg
from .social import (
    SocialError, app_redirect, google_desktop_refresh, google_desktop_token,
    meta_token, tiktok_refresh, tiktok_token,
)
from .store import Store, StoreError, site_of
from .ytdlp_service import BadURLError, ResolveError, Resolver, download_video, validate_url

log = logging.getLogger("reaction_studio")


class ResolveRequest(BaseModel):
    url: str


class DownloadRequest(BaseModel):
    url: str
    quality: Literal["best", "1080", "720", "480", "360"] = "best"


class CodeRequest(BaseModel):
    code: str
    redirect_uri: str
    code_verifier: str | None = None


class RefreshRequest(BaseModel):
    refresh_token: str


class EventRequest(BaseModel):
    """Something the app did, for the dashboard's counts: no video, account or personal details."""

    kind: Literal["export", "post", "source"]
    platform: str | None = Field(default=None, max_length=40)
    ok: bool = True
    detail: str | None = Field(default=None, max_length=200)


class Usage:
    """Counts things in the background, so a slow database never holds up a request."""

    def __init__(self, store: Store):
        self.store = store
        self._pool = ThreadPoolExecutor(max_workers=1, thread_name_prefix="rs-usage")

    def count(self, kind: str, platform: str | None = None, ok: bool = True, detail: str | None = None) -> None:
        self._pool.submit(self.store.record, kind, platform, ok, detail)

    def keep_stats(self, snapshot: channels.Snapshot) -> None:
        """Stores channel numbers from the app after the reply has gone."""
        def save() -> None:
            try:
                channels.save(self.store, snapshot)
            except StoreError as err:
                log.warning("channel numbers not stored: %s", err)
        self._pool.submit(save)

    def flush(self) -> None:
        self._pool.submit(lambda: None).result()

    def shutdown(self) -> None:
        self._pool.shutdown(wait=True)


def js_runtime() -> str | None:
    if shutil.which("deno"):
        return "deno"
    if shutil.which("node"):
        return "node"
    return None


def create_app(settings: Settings | None = None, *, resolver: Resolver | None = None,
               download_fn: DownloadFn | None = None, background: bool = True,
               store: Store | None = None) -> FastAPI:
    ensure_tool_path()
    settings = settings or load_settings()
    resolver = resolver or Resolver(settings)
    store = store or Store.open(settings.database_url, settings.data_dir)
    usage = Usage(store)

    def download_finished(job, ok: bool) -> None:
        usage.count("download", site_of(job.url), ok, None if ok else job.error)

    manager = JobManager(settings, download_fn or download_video, on_finish=download_finished)
    cleaner = CleanupThread(manager)

    @asynccontextmanager
    async def lifespan(_: FastAPI):
        if background:
            wipe_orphans(manager)
            cleaner.start()
        yield
        cleaner.stop()
        manager.shutdown()
        usage.shutdown()

    app = FastAPI(title="Reaction Studio download server", version="0.1.0", lifespan=lifespan)
    app.state.settings = settings
    app.state.jobs = manager
    app.state.resolver = resolver
    app.state.store = store
    app.state.usage = usage

    def require_token(authorization: str | None = Header(default=None)) -> None:
        scheme, _, given = (authorization or "").partition(" ")
        if scheme.lower() != "bearer" or not hmac.compare_digest(
                given.strip().encode(), settings.token.encode()):
            raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Missing or wrong server token",
                                headers={"WWW-Authenticate": "Bearer"})

    public = APIRouter(prefix="/v1")
    private = APIRouter(prefix="/v1", dependencies=[Depends(require_token)])

    @public.get("/health")
    def health() -> dict:
        return {"ok": True, "yt_dlp": yt_dlp.version.__version__, "ffmpeg": have_ffmpeg(),
                "js_runtime": js_runtime()}

    # Public: a fresh install reads its switches before it has a token.
    @public.get("/features")
    def get_features() -> dict:
        try:
            stored = store.features()
        except StoreError as err:
            # The app keeps the switches it last saw rather than turning everything back on.
            raise HTTPException(status.HTTP_503_SERVICE_UNAVAILABLE, str(err)) from err
        return {"features": feature_list.resolve(stored)}

    @private.post("/events", status_code=status.HTTP_202_ACCEPTED)
    def post_event(body: EventRequest) -> dict:
        usage.count(body.kind, body.platform, body.ok, body.detail)
        return {"ok": True}

    @private.post("/stats", status_code=status.HTTP_202_ACCEPTED)
    async def post_stats(request: Request) -> dict:
        """Your channels' numbers, read by the app with its own logins, for the dashboard."""
        if int(request.headers.get("content-length") or 0) > channels.MAX_BODY:
            raise HTTPException(status.HTTP_413_CONTENT_TOO_LARGE, "Too many numbers at once")
        body = await request.body()
        if len(body) > channels.MAX_BODY:
            raise HTTPException(status.HTTP_413_CONTENT_TOO_LARGE, "Too many numbers at once")
        try:
            snapshot = channels.Snapshot.model_validate_json(body)
        except ValidationError as err:
            raise HTTPException(status.HTTP_422_UNPROCESSABLE_CONTENT, f"Bad numbers: {channels.problem(err)}") from err
        usage.keep_stats(snapshot)
        return {"ok": True}

    @private.post("/resolve")
    def resolve(body: ResolveRequest) -> dict:
        try:
            return resolver.resolve(body.url)
        except BadURLError as err:
            raise HTTPException(status.HTTP_400_BAD_REQUEST, str(err)) from err
        except ResolveError as err:
            raise HTTPException(status.HTTP_502_BAD_GATEWAY, str(err)) from err

    @private.post("/downloads", status_code=status.HTTP_202_ACCEPTED)
    def create_download(body: DownloadRequest) -> dict:
        try:
            url = validate_url(body.url)
        except BadURLError as err:
            raise HTTPException(status.HTTP_400_BAD_REQUEST, str(err)) from err
        job = manager.submit(url, body.quality)
        return {"id": job.id, "status": "queued"}

    @private.get("/downloads/{job_id}")
    def get_download(job_id: str) -> dict:
        snap = manager.snapshot(job_id)
        if snap is None:
            raise HTTPException(status.HTTP_404_NOT_FOUND, "Unknown download")
        return snap

    @private.get("/downloads/{job_id}/file")
    def get_file(job_id: str):
        job = manager.get(job_id)
        if job is None:
            raise HTTPException(status.HTTP_404_NOT_FOUND, "Unknown download")
        if job.status != "done" or job.file is None:
            raise HTTPException(status.HTTP_409_CONFLICT, "Download is not finished yet")
        if not job.file.is_file():
            raise HTTPException(status.HTTP_404_NOT_FOUND, "File was already cleaned up")
        manager.mark_fetched(job_id)
        return FileResponse(job.file, media_type="video/mp4", filename=job.file.name)

    @private.delete("/downloads/{job_id}", status_code=status.HTTP_204_NO_CONTENT)
    def delete_download(job_id: str) -> Response:
        if not manager.delete(job_id):
            raise HTTPException(status.HTTP_404_NOT_FOUND, "Unknown download")
        return Response(status_code=status.HTTP_204_NO_CONTENT)

    # Social logins: the app posts by itself; these are the steps that need an app secret.
    social = settings.social

    def social_call(fn, *args, counted: str | None = None):
        try:
            result = fn(social, *args)
        except SocialError as err:
            if counted:
                usage.count("login", counted, False, str(err))
            raise HTTPException(status.HTTP_502_BAD_GATEWAY, str(err)) from err
        if counted:
            usage.count("login", counted)
        return result

    @private.get("/social/config")
    def social_config() -> dict:
        return social.public_config()

    covers = Covers()

    @private.post("/social/covers", status_code=status.HTTP_201_CREATED)
    async def upload_cover(request: Request, response: Response, flags: dict = Depends(get_features)) -> dict:
        if not flags["features"]["post.covers"] or not flags["features"]["post.instagram"]:
            raise HTTPException(status.HTTP_403_FORBIDDEN, "Instagram covers are disabled")
        response.headers["Cache-Control"] = "no-store"
        return {"id": await covers.upload(request)}

    @public.get("/social/covers/{key}.jpg")
    @public.head("/social/covers/{key}.jpg")
    async def read_cover(key: str, request: Request) -> Response:
        jpeg = covers.get(key)
        return Response(content=jpeg if request.method == "GET" else b"", media_type="image/jpeg",
                        headers={"Content-Length": str(len(jpeg)), "Cache-Control": "no-store",
                                 "X-Content-Type-Options": "nosniff", "X-Robots-Tag": "noindex"})

    @private.delete("/social/covers/{key}", status_code=status.HTTP_204_NO_CONTENT)
    async def delete_cover(key: str) -> Response:
        covers.delete(key)
        return Response(status_code=status.HTTP_204_NO_CONTENT)

    @private.post("/social/google-desktop/token")
    def google_desktop_login(body: CodeRequest) -> dict:
        return social_call(google_desktop_token, body.code, body.redirect_uri, body.code_verifier, counted="youtube")

    @private.post("/social/google-desktop/refresh")
    def google_desktop_renew(body: RefreshRequest) -> dict:
        return social_call(google_desktop_refresh, body.refresh_token)

    @private.post("/social/meta/token")
    def meta_login(body: CodeRequest) -> dict:
        return social_call(meta_token, body.code, body.redirect_uri, counted="meta")

    @private.post("/social/tiktok/token")
    def tiktok_login(body: CodeRequest) -> dict:
        return social_call(tiktok_token, body.code, body.redirect_uri, body.code_verifier, counted="tiktok")

    @private.post("/social/tiktok/refresh")
    def tiktok_renew(body: RefreshRequest) -> dict:
        return social_call(tiktok_refresh, body.refresh_token)

    # Public pages that platforms (TikTok, Meta, Google) ask apps to link to.
    @app.get("/", response_class=HTMLResponse, include_in_schema=False)
    def home() -> str:
        return HOME

    @app.get("/tiktok{code}.txt", response_class=PlainTextResponse, include_in_schema=False)
    def tiktok_site_verification(code: str) -> str:
        if code not in social.tiktok_site_codes:
            raise HTTPException(status.HTTP_404_NOT_FOUND, "Not found")
        return f"tiktok-developers-site-verification={code}"

    @app.get("/privacy", response_class=HTMLResponse, include_in_schema=False)
    def privacy() -> str:
        return PRIVACY

    @app.get("/terms", response_class=HTMLResponse, include_in_schema=False)
    def terms() -> str:
        return TERMS

    @app.get("/oauth/callback", include_in_schema=False)
    def oauth_callback(request: Request) -> RedirectResponse:
        # Platforms only redirect to https; this hands the code (and state) to the app.
        return RedirectResponse(app_redirect(request.url.query), status_code=status.HTTP_302_FOUND)

    app.include_router(public)
    app.include_router(private)

    config = social.public_config()
    facts = ServerFacts(
        started=time.time(),
        versions=lambda: {"yt_dlp": yt_dlp.version.__version__, "ffmpeg": have_ffmpeg(),
                          "js_runtime": js_runtime()},
        platforms={"Instagram & Facebook": config["meta"], "YouTube": config["youtube"], "X": config["x"],
                   "TikTok": config["tiktok"]},
    )
    app.include_router(build_router(AdminAuth(settings.admin_password, settings.token), store, manager, facts))
    return app
