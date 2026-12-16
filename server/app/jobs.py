"""In-process download job manager (ThreadPoolExecutor, thread-safe job table)."""

from __future__ import annotations

import logging
import shutil
import threading
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
from pathlib import Path
from typing import Any, Callable

from .config import Settings
from .ytdlp_service import ResolveError, clean_error

log = logging.getLogger("reaction_studio.jobs")

# (url, quality, job_dir, settings, report) -> final file path
DownloadFn = Callable[[str, str, Path, Settings, Callable[..., None]], Path]
# (job, succeeded) once a download has finished or failed
FinishFn = Callable[["Job", bool], None]


@dataclass
class Job:
    id: str
    url: str
    quality: str
    dir: Path
    status: str = "queued"
    progress: float = 0.0
    stage: str = "Queued"
    title: str | None = None
    file: Path | None = None
    filesize: int | None = None
    error: str | None = None
    created: float = field(default_factory=time.time)
    fetched_at: float | None = None

    def public(self) -> dict[str, Any]:
        return {
            "id": self.id,
            "status": self.status,
            "progress": round(self.progress, 4),
            "stage": self.stage,
            "title": self.title,
            "filename": self.file.name if self.file else None,
            "filesize": self.filesize,
            "error": self.error,
        }


class JobManager:
    def __init__(self, settings: Settings, download_fn: DownloadFn, max_workers: int = 2,
                 on_finish: FinishFn | None = None):
        self.settings = settings
        self.download_fn = download_fn
        self.on_finish = on_finish
        self._jobs: dict[str, Job] = {}
        self._lock = threading.Lock()
        self._pool = ThreadPoolExecutor(max_workers=max_workers, thread_name_prefix="rs-dl")
        settings.jobs_dir.mkdir(parents=True, exist_ok=True)

    # -- public API ------------------------------------------------------------------------
    def submit(self, url: str, quality: str) -> Job:
        job_id = uuid.uuid4().hex
        job = Job(id=job_id, url=url, quality=quality, dir=self.settings.jobs_dir / job_id)
        with self._lock:
            self._jobs[job_id] = job
        self._pool.submit(self._run, job_id)
        return job

    def get(self, job_id: str) -> Job | None:
        with self._lock:
            return self._jobs.get(job_id)

    def snapshot(self, job_id: str) -> dict[str, Any] | None:
        with self._lock:
            job = self._jobs.get(job_id)
            return job.public() if job else None

    def mark_fetched(self, job_id: str) -> None:
        with self._lock:
            job = self._jobs.get(job_id)
            if job:
                job.fetched_at = time.time()

    def delete(self, job_id: str) -> bool:
        with self._lock:
            job = self._jobs.pop(job_id, None)
        if not job:
            return False
        shutil.rmtree(job.dir, ignore_errors=True)
        return True

    def all_jobs(self) -> list[Job]:
        with self._lock:
            return list(self._jobs.values())

    def shutdown(self) -> None:
        self._pool.shutdown(wait=False, cancel_futures=True)

    # -- worker ----------------------------------------------------------------------------
    def _update(self, job_id: str, **changes: Any) -> None:
        with self._lock:
            job = self._jobs.get(job_id)
            if not job:
                return
            for key, value in changes.items():
                if value is None:
                    continue
                if key == "progress":
                    value = max(job.progress, min(float(value), 1.0))
                setattr(job, key, value)

    def _run(self, job_id: str) -> None:
        job = self.get(job_id)
        if not job:
            return  # deleted while queued
        self._update(job_id, status="downloading", stage="Starting")

        def report(progress: float | None = None, status: str | None = None,
                   stage: str | None = None, title: str | None = None) -> None:
            if self.get(job_id) is None:
                raise RuntimeError("job deleted")
            self._update(job_id, progress=progress, status=status, stage=stage, title=title)

        try:
            path = self.download_fn(job.url, job.quality, job.dir, self.settings, report)
            size = path.stat().st_size
            self._update(job_id, status="done", progress=1.0, stage="Done", file=path, filesize=size)
            log.info("job %s done: %s (%d bytes)", job_id, path.name, size)
            self._finished(job_id, True)
        except ResolveError as err:
            self._fail(job_id, str(err))
        except Exception as err:  # noqa: BLE001 - surface any failure to the app
            if self.get(job_id) is None:
                shutil.rmtree(job.dir, ignore_errors=True)
                return
            log.exception("job %s failed", job_id)
            self._fail(job_id, clean_error(err))

    def _fail(self, job_id: str, message: str) -> None:
        self._update(job_id, status="error", stage="Failed", error=message)
        self._finished(job_id, False)

    def _finished(self, job_id: str, ok: bool) -> None:
        job = self.get(job_id)
        if job is None or self.on_finish is None:
            return
        try:
            self.on_finish(job, ok)
        except Exception:  # noqa: BLE001 - counting must never break a download
            log.exception("on_finish failed for job %s", job_id)
