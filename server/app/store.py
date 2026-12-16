"""Feature switches and usage counts for the admin dashboard.

With RS_DATABASE_URL (a Postgres address, for example a free Neon database) they are kept there and
survive restarts. Without it they go to SQLite in the data folder: enough on a Mac, but a host that
starts every run on a clean disk (Render's free plan) forgets them whenever the server restarts.
"""

from __future__ import annotations

import logging
import sqlite3
import ssl
import threading
import time
from pathlib import Path
from typing import Any, Callable
from urllib.parse import parse_qs, unquote, urlsplit

log = logging.getLogger("reaction_studio.store")

EVENT_KINDS = frozenset({"download", "export", "post", "source", "login"})
KEEP_EVENTS = 400 * 86400  # about 13 months

_SCHEMA = (
    "CREATE TABLE IF NOT EXISTS features (key TEXT PRIMARY KEY, enabled BOOLEAN NOT NULL,"
    " updated DOUBLE PRECISION NOT NULL)",
    "CREATE TABLE IF NOT EXISTS events (at DOUBLE PRECISION NOT NULL, kind TEXT NOT NULL,"
    " platform TEXT, ok BOOLEAN NOT NULL, detail TEXT)",
    "CREATE INDEX IF NOT EXISTS events_at ON events (at)",
    # Channel numbers the app sends (app/lib/core/stats): the latest snapshots, one row per day and
    # platform for the growth charts, and the last-known numbers of every post.
    "CREATE TABLE IF NOT EXISTS stat_snapshots (at DOUBLE PRECISION NOT NULL, body TEXT NOT NULL)",
    "CREATE TABLE IF NOT EXISTS stat_daily (day TEXT NOT NULL, platform TEXT NOT NULL, followers BIGINT,"
    " views BIGINT, posts BIGINT, PRIMARY KEY (day, platform))",
    "CREATE TABLE IF NOT EXISTS stat_posts (platform TEXT NOT NULL, post_id TEXT NOT NULL, project TEXT,"
    " project_title TEXT, posted_at DOUBLE PRECISION, url TEXT, title TEXT, thumb TEXT, kind TEXT, views BIGINT,"
    " likes BIGINT, comments BIGINT, shares BIGINT, saves BIGINT, reach BIGINT, watch_sec DOUBLE PRECISION,"
    " minutes DOUBLE PRECISION, updated DOUBLE PRECISION NOT NULL, PRIMARY KEY (platform, post_id))",
)

Query = tuple[str, tuple]


class StoreError(Exception):
    pass


class Store:
    """Runs a handful of SQL statements written for both SQLite and Postgres (`?` placeholders)."""

    def __init__(self, connect: Callable[[], Any], *, kind: str, where: str, placeholder: str = "?"):
        self._connect = connect
        self.kind = kind
        self.where = where
        self._placeholder = placeholder
        self._ready = False
        self._lock = threading.Lock()

    @property
    def lasting(self) -> bool:
        """Whether what is stored survives a restart on a host with a clean disk."""
        return self.kind == "postgres"

    @classmethod
    def open(cls, database_url: str | None, data_dir: Path) -> Store:
        if database_url:
            return cls(postgres_connector(database_url), kind="postgres",
                       where=urlsplit(database_url).hostname or "Postgres", placeholder="%s")
        path = data_dir / "dashboard.sqlite3"
        path.parent.mkdir(parents=True, exist_ok=True)
        return cls(lambda: sqlite3.connect(path, timeout=10), kind="sqlite", where=str(path))

    # -- SQL -------------------------------------------------------------------------------
    def _execute(self, statements: list[Query], fetch: bool = False) -> list[tuple]:
        results = self._execute_all(statements, fetch)
        return results[-1] if results else []

    def _execute_all(self, statements: list[Query], fetch: bool = False) -> list[list[tuple]]:
        """Runs the statements over one connection, in one transaction; with fetch, each one's rows."""
        try:
            conn = self._connect()
        except Exception as err:  # noqa: BLE001 - any driver or network failure
            raise StoreError(f"Can't reach the {self.kind} database: {err}") from err
        try:
            cur = conn.cursor()
            results: list[list[tuple]] = []
            for sql, params in statements:
                cur.execute(sql.replace("?", self._placeholder), params)
                results.append([tuple(r) for r in cur.fetchall()] if fetch else [])
            conn.commit()
            return results
        except Exception as err:  # noqa: BLE001
            raise StoreError(f"The {self.kind} database refused a request: {err}") from err
        finally:
            try:
                conn.close()
            except Exception:  # noqa: BLE001
                pass

    def _run(self, sql: str, params: tuple = (), fetch: bool = False) -> list[tuple]:
        self._prepare()
        return self._execute([(sql, params)], fetch)

    def _prepare(self) -> None:
        if self._ready:
            return
        with self._lock:
            if self._ready:
                return
            self._execute([(s, ()) for s in _SCHEMA]
                          + [("DELETE FROM events WHERE at < ?", (time.time() - KEEP_EVENTS,))])
            self._ready = True

    def read_many(self, queries: list[Query]) -> list[list[tuple]]:
        """Each query's rows, over one connection: a page that needs several reads waits once."""
        self._prepare()
        return self._execute_all(queries, fetch=True)

    def write(self, statements: list[Query]) -> None:
        """Runs the statements in one transaction."""
        if not statements:
            return
        self._prepare()
        self._execute(statements)

    @staticmethod
    def upsert(table: str, columns: tuple[str, ...], keys: tuple[str, ...], rows: list[tuple],
               keep: tuple[str, ...] = (), chunk: int = 400) -> list[Query]:
        """Multi-row INSERT ... ON CONFLICT statements: one round trip per [chunk] rows, not one per row.

        Columns in [keep] keep their stored value when the new one is NULL.
        """
        updates = ", ".join(
            f"{c} = COALESCE(excluded.{c}, {table}.{c})" if c in keep else f"{c} = excluded.{c}"
            for c in columns if c not in keys)
        one = "(" + ", ".join("?" for _ in columns) + ")"
        out: list[Query] = []
        for start in range(0, len(rows), chunk):
            part = rows[start:start + chunk]
            sql = (f"INSERT INTO {table} ({', '.join(columns)}) VALUES {', '.join(one for _ in part)}"
                   f" ON CONFLICT ({', '.join(keys)}) DO UPDATE SET {updates}")
            out.append((sql, tuple(v for row in part for v in row)))
        return out

    # -- features --------------------------------------------------------------------------
    FEATURES_QUERY: Query = ("SELECT key, enabled FROM features", ())

    @staticmethod
    def parse_features(rows: list[tuple]) -> dict[str, bool]:
        return {key: bool(on) for key, on in rows}

    def features(self) -> dict[str, bool]:
        return self.parse_features(self._run(*self.FEATURES_QUERY, fetch=True))

    def set_features(self, values: dict[str, bool]) -> None:
        now = time.time()
        self.write(self.upsert("features", ("key", "enabled", "updated"), ("key",),
                               [(key, bool(on), now) for key, on in values.items()]))

    # -- usage -----------------------------------------------------------------------------
    def record(self, kind: str, platform: str | None = None, ok: bool = True, detail: str | None = None,
               at: float | None = None) -> None:
        """Counts one thing that happened. Never raises: a missing count shouldn't break a download."""
        try:
            self._run("INSERT INTO events (at, kind, platform, ok, detail) VALUES (?, ?, ?, ?, ?)",
                      (time.time() if at is None else at, kind, platform, bool(ok),
                       detail[:300] if detail else None))
        except StoreError as err:
            log.warning("usage not recorded (%s): %s", kind, err)

    @staticmethod
    def counts_query(*since: float) -> Query:
        windows = "".join(", SUM(CASE WHEN at >= ? THEN 1 ELSE 0 END)" for _ in since)
        return (f"SELECT kind, platform, ok, COUNT(*){windows} FROM events GROUP BY kind, platform, ok",
                tuple(since))

    @staticmethod
    def parse_counts(rows: list[tuple]) -> dict[tuple[str, str | None, bool], list[int]]:
        return {(kind, platform, bool(ok)): [int(n or 0) for n in numbers]
                for kind, platform, ok, *numbers in rows}

    def counts(self, *since: float) -> dict[tuple[str, str | None, bool], list[int]]:
        """(kind, platform, ok) -> [how many ever, how many since each given time]."""
        return self.parse_counts(self._run(*self.counts_query(*since), fetch=True))

    @staticmethod
    def recent_query(limit: int = 25) -> Query:
        return ("SELECT at, kind, platform, ok, detail FROM events ORDER BY at DESC LIMIT ?", (limit,))

    @staticmethod
    def parse_recent(rows: list[tuple]) -> list[dict[str, Any]]:
        return [{"at": at, "kind": kind, "platform": platform, "ok": bool(ok), "detail": detail}
                for at, kind, platform, ok, detail in rows]

    def recent(self, limit: int = 25) -> list[dict[str, Any]]:
        return self.parse_recent(self._run(*self.recent_query(limit), fetch=True))


def postgres_connector(url: str) -> Callable[[], Any]:
    """A connect function for a postgres:// address, as Neon and others give them.

    TLS is on unless the address says sslmode=disable, and the server's certificate is checked.
    """
    import pg8000.dbapi

    parts = urlsplit(url)
    if parts.scheme not in ("postgres", "postgresql"):
        raise ValueError("RS_DATABASE_URL must start with postgres:// or postgresql://")
    mode = parse_qs(parts.query).get("sslmode", ["require"])[0]
    context = None if mode == "disable" else ssl.create_default_context()

    def connect():
        return pg8000.dbapi.connect(
            user=unquote(parts.username or ""),
            password=unquote(parts.password or ""),
            host=parts.hostname or "localhost",
            port=parts.port or 5432,
            database=unquote(parts.path.lstrip("/")) or None,
            ssl_context=context,
            timeout=15,
            application_name="reaction-studio",
        )

    return connect


_SITES = {
    "youtube": ("youtube.com", "youtu.be"),
    "tiktok": ("tiktok.com",),
    "instagram": ("instagram.com",),
    "facebook": ("facebook.com", "fb.watch"),
    "x": ("x.com", "twitter.com"),
}


def site_of(url: str) -> str:
    """youtube, tiktok, instagram, facebook, x, or the bare domain."""
    host = (urlsplit(url).hostname or "").lower()
    for name, domains in _SITES.items():
        if any(host == d or host.endswith("." + d) for d in domains):
            return name
    return host.removeprefix("www.") or "other"
