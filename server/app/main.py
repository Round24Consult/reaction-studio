"""FastAPI app: /v1/health, /v1/resolve, /v1/downloads, /v1/social and the login redirect."""

from __future__ import annotations

import hmac
import logging
import shutil
from contextlib import asynccontextmanager
from typing import Literal

import yt_dlp
from fastapi import APIRouter, Depends, FastAPI, Header, HTTPException, Request, Response, status
from fastapi.responses import FileResponse, HTMLResponse, PlainTextResponse, RedirectResponse
from pydantic import BaseModel

from .cleanup import CleanupThread, wipe_orphans
from .config import Settings, ensure_tool_path, load_settings
from .jobs import DownloadFn, JobManager
from .legal import HOME, PRIVACY, TERMS
from .media import have_ffmpeg
from .social import SocialError, app_redirect, meta_token, tiktok_refresh, tiktok_token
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


def js_runtime() -> str | None:
    if shutil.which("deno"):
        return "deno"
    if shutil.which("node"):
        return "node"
    return None


def create_app(settings: Settings | None = None, *, resolver: Resolver | None = None,
               download_fn: DownloadFn | None = None, background: bool = True) -> FastAPI:
    ensure_tool_path()
    settings = settings or load_settings()
    resolver = resolver or Resolver(settings)
    manager = JobManager(settings, download_fn or download_video)
    cleaner = CleanupThread(manager)

    @asynccontextmanager
    async def lifespan(_: FastAPI):
        if background:
            wipe_orphans(manager)
            cleaner.start()
        yield
        cleaner.stop()
        manager.shutdown()

    app = FastAPI(title="Reaction Studio download server", version="0.1.0", lifespan=lifespan)
    app.state.settings = settings
    app.state.jobs = manager
    app.state.resolver = resolver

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

    def social_call(fn, *args):
        try:
            return fn(social, *args)
        except SocialError as err:
            raise HTTPException(status.HTTP_502_BAD_GATEWAY, str(err)) from err

    @private.get("/social/config")
    def social_config() -> dict:
        return social.public_config()

    @private.post("/social/meta/token")
    def meta_login(body: CodeRequest) -> dict:
        return social_call(meta_token, body.code, body.redirect_uri)

    @private.post("/social/tiktok/token")
    def tiktok_login(body: CodeRequest) -> dict:
        return social_call(tiktok_token, body.code, body.redirect_uri, body.code_verifier)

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
    return app
