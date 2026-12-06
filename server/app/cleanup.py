"""Background cleanup: drop job files 2h after creation or 30 min after the app fetched them.

Two hours is plenty for the app to fetch a file and keeps a small host's disk (Render's free
plan) from filling up.
"""

from __future__ import annotations

import logging
import shutil
import threading
import time

from .jobs import JobManager

log = logging.getLogger("reaction_studio.cleanup")

MAX_AGE = 2 * 3600
FETCHED_GRACE = 30 * 60


def sweep(manager: JobManager, now: float | None = None) -> list[str]:
    """Delete expired jobs and orphan job folders; return deleted job ids."""
    now = time.time() if now is None else now
    removed: list[str] = []
    known = set()
    for job in manager.all_jobs():
        known.add(job.id)
        busy = job.status in ("queued", "downloading", "processing")
        too_old = now - job.created > MAX_AGE
        fetched = job.fetched_at is not None and now - job.fetched_at > FETCHED_GRACE
        if (too_old and not busy) or fetched:
            manager.delete(job.id)
            removed.append(job.id)
    jobs_dir = manager.settings.jobs_dir
    if jobs_dir.is_dir():
        for child in jobs_dir.iterdir():
            if child.is_dir() and child.name not in known and now - child.stat().st_mtime > MAX_AGE:
                shutil.rmtree(child, ignore_errors=True)
    if removed:
        log.info("cleanup removed %d job(s)", len(removed))
    return removed


def wipe_orphans(manager: JobManager) -> None:
    """On startup no job table exists yet, so every folder on disk is unreachable."""
    jobs_dir = manager.settings.jobs_dir
    if jobs_dir.is_dir():
        for child in jobs_dir.iterdir():
            if child.is_dir():
                shutil.rmtree(child, ignore_errors=True)


class CleanupThread(threading.Thread):
    def __init__(self, manager: JobManager, interval: float = 600.0):
        super().__init__(name="rs-cleanup", daemon=True)
        self.manager = manager
        self.interval = interval
        self._stop_event = threading.Event()

    def run(self) -> None:
        while not self._stop_event.wait(self.interval):
            try:
                sweep(self.manager)
            except Exception:  # noqa: BLE001
                log.exception("cleanup sweep failed")

    def stop(self) -> None:
        self._stop_event.set()
