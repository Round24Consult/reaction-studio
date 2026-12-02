"""`python -m app`: print how to connect from the phone, then serve."""

from __future__ import annotations

import logging
import re
import subprocess

import uvicorn

from .config import ENV_FILE, ensure_tool_path, load_settings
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


def main() -> None:
    logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")
    ensure_tool_path()
    settings = load_settings()
    urls = []
    if (host := local_hostname()):
        urls.append(f"http://{host}.local:{settings.port}")
    urls += [f"http://{ip}:{settings.port}" for ip in lan_addresses()]
    bar = "=" * 64
    print(bar)
    print("Reaction Studio download server")
    print("Server URL for the app's Settings (phone on the same Wi-Fi):")
    for url in urls or [f"http://<this-machine's-address>:{settings.port}"]:
        print(f"   {url}")
    note = f" (new, saved to {ENV_FILE})" if settings.token_generated else " (RS_TOKEN)"
    print(f"Token{note}:\n   {settings.token}")
    print(bar, flush=True)
    uvicorn.run(create_app(settings), host=settings.host, port=settings.port, log_level="info")


if __name__ == "__main__":
    main()
