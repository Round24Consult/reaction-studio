"""Settings from the environment and server/.env (environment wins)."""

from __future__ import annotations

import os
import secrets
from dataclasses import dataclass, field
from pathlib import Path

from .social import SocialSettings, load_social

SERVER_DIR = Path(__file__).resolve().parent.parent
ENV_FILE = SERVER_DIR / ".env"

# launchd starts processes with a minimal PATH; ffmpeg, ffprobe and deno live in Homebrew.
_EXTRA_PATHS = ("/opt/homebrew/bin", "/usr/local/bin")


@dataclass(frozen=True)
class Settings:
    token: str
    host: str = "0.0.0.0"
    port: int = 8787
    data_dir: Path = SERVER_DIR / "data"
    max_height: int = 1080
    cookies_file: Path | None = None
    token_generated: bool = False
    social: SocialSettings = field(default_factory=SocialSettings)
    # The admin dashboard at /admin is off until a password is set.
    admin_password: str = ""
    # Postgres for the dashboard's switches and counts (otherwise SQLite in data_dir).
    database_url: str = ""

    @property
    def jobs_dir(self) -> Path:
        return self.data_dir / "jobs"


def read_env_file(path: Path) -> dict[str, str]:
    values: dict[str, str] = {}
    if not path.is_file():
        return values
    for raw in path.read_text().splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, value = line.partition("=")
        key = key.strip().removeprefix("export ").strip()
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "'\"":
            value = value[1:-1]
        values[key] = value
    return values


def ensure_tool_path() -> None:
    parts = os.environ.get("PATH", "").split(os.pathsep)
    missing = [p for p in _EXTRA_PATHS if p not in parts and Path(p).is_dir()]
    if missing:
        os.environ["PATH"] = os.pathsep.join([*parts, *missing])


def load_settings(env_file: Path = ENV_FILE, environ: dict[str, str] | None = None) -> Settings:
    """Load settings; generate and persist RS_TOKEN on first run."""
    env = {**read_env_file(env_file), **(os.environ if environ is None else environ)}

    token = env.get("RS_TOKEN", "").strip()
    generated = False
    if not token:
        token = secrets.token_urlsafe(24)
        generated = True
        prefix = ""
        if env_file.is_file() and not env_file.read_text().endswith("\n") and env_file.stat().st_size:
            prefix = "\n"
        with env_file.open("a") as fh:
            fh.write(f"{prefix}RS_TOKEN={token}\n")
        try:
            env_file.chmod(0o600)
        except OSError:
            pass

    data_dir = Path(env.get("RS_DATA_DIR") or SERVER_DIR / "data")
    if not data_dir.is_absolute():
        data_dir = SERVER_DIR / data_dir
    cookies = env.get("RS_COOKIES_FILE", "").strip()

    return Settings(
        token=token,
        host=env.get("RS_HOST", "0.0.0.0") or "0.0.0.0",
        port=int(env.get("RS_PORT", "8787") or 8787),
        data_dir=data_dir,
        max_height=int(env.get("RS_MAX_HEIGHT", "1080") or 1080),
        cookies_file=Path(cookies).expanduser() if cookies else None,
        token_generated=generated,
        social=load_social(env),
        admin_password=env.get("RS_ADMIN_PASSWORD", "").strip(),
        database_url=(env.get("RS_DATABASE_URL") or env.get("DATABASE_URL") or "").strip(),
    )
