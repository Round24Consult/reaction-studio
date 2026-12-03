"""`python -m app`: print how to connect from the phone, then serve."""

from __future__ import annotations

import logging
import re
import subprocess

import uvicorn

from .config import ENV_FILE, Settings, ensure_tool_path, load_settings
from .main import create_app


def lan_addresses() -> list[str]:
    try:
        out = subprocess.run(["ifconfig"], capture_output=True, text=True, timeout=5).stdout
    except (OSError, subprocess.SubprocessError):
        return []
    ips = re.findall(r"inet (\d+\.\d+\.\d+\.\d+)", out)
    return [ip for ip in dict.fromkeys(ips) if not ip.startswith(("127.", "169.254."))]


def local_hostname() -> str | None:
    try:
        name = subprocess.run(["scutil", "--get", "LocalHostName"], capture_output=True,
                              text=True, timeout=5).stdout.strip()
        return name or None
    except (OSError, subprocess.SubprocessError):
        return None


def banner(settings: Settings, urls: list[str]) -> str:
    """The startup message. It shows the token only when it was just generated: a token that
    came from RS_TOKEN or server/.env stays out of the output, which hosts keep as logs."""
    bar = "=" * 64
    lines = [bar, "Reaction Studio download server",
             "Server URL for the app's Settings (phone on the same Wi-Fi):"]
    lines += [f"   {url}" for url in urls or [f"http://<this-machine's-address>:{settings.port}"]]
    if settings.token_generated:
        lines.append(f"Token (new, saved to {ENV_FILE}):\n   {settings.token}")
    else:
        lines.append(f"Token: set by RS_TOKEN (not shown; it is in {ENV_FILE} or your host's settings)")
    lines.append(bar)
    return "\n".join(lines)


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    ensure_tool_path()
    settings = load_settings()
    urls = []
    if (host := local_hostname()):
        urls.append(f"http://{host}.local:{settings.port}")
    urls += [f"http://{ip}:{settings.port}" for ip in lan_addresses()]
    print(banner(settings, urls), flush=True)
    uvicorn.run(create_app(settings), host=settings.host, port=settings.port, log_level="info")


if __name__ == "__main__":
    main()
