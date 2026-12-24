"""Login help for posting to social platforms.

The app uploads videos itself, straight from the phone. The server only does what needs an app
secret, which must not be in the app: finishing Meta's and TikTok's logins and refreshing TikTok's
tokens. It also bounces the platforms' https login redirect back into the app (rv24://oauth).
"""

from __future__ import annotations

import json
import re
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass

GRAPH = "https://graph.facebook.com/v23.0"
TIKTOK_TOKEN_URL = "https://open.tiktokapis.com/v2/oauth/token/"
APP_CALLBACK = "rv24://oauth"


class SocialError(Exception):
    """A platform refused a login step; the message is safe to show."""


@dataclass(frozen=True)
class SocialSettings:
    """Public ids go to the app; secrets stay here."""

    public_url: str = ""
    meta_app_id: str = ""
    meta_app_secret: str = ""
    # Facebook Login for Business picks permissions from a saved configuration.
    meta_config_id: str = ""
    tiktok_client_key: str = ""
    tiktok_client_secret: str = ""
    x_client_id: str = ""
    google_ios_client_id: str = ""
    google_desktop_client_id: str = ""
    google_desktop_client_secret: str = ""
    # TikTok checks URL ownership with a file at /tiktok<code>.txt; the codes, comma-separated.
    tiktok_site_codes: tuple[str, ...] = ()

    @property
    def redirect_uri(self) -> str:
        return f"{self.public_url.rstrip('/')}/oauth/callback" if self.public_url else ""

    def public_config(self) -> dict:
        return {
            "redirect_uri": self.redirect_uri,
            "meta_app_id": self.meta_app_id or None,
            "meta_config_id": self.meta_config_id or None,
            "meta": bool(self.meta_app_id and self.meta_app_secret and self.redirect_uri),
            "tiktok_client_key": self.tiktok_client_key or None,
            "tiktok": bool(self.tiktok_client_key and self.tiktok_client_secret and self.redirect_uri),
            "x_client_id": self.x_client_id or None,
            "x": bool(self.x_client_id and self.redirect_uri),
            "google_ios_client_id": self.google_ios_client_id or None,
            "youtube": bool(self.google_ios_client_id),
            "google_desktop_client_id": self.google_desktop_client_id or None,
            "youtube_desktop": bool(self.google_desktop_client_id and self.google_desktop_client_secret),
        }


def load_social(env: dict[str, str]) -> SocialSettings:
    def get(key: str) -> str:
        return env.get(key, "").strip()

    return SocialSettings(
        # Render sets RENDER_EXTERNAL_URL to the service's https address.
        public_url=get("RS_PUBLIC_URL") or get("RENDER_EXTERNAL_URL"),
        meta_app_id=get("RS_META_APP_ID"),
        meta_app_secret=get("RS_META_APP_SECRET"),
        meta_config_id=get("RS_META_CONFIG_ID"),
        tiktok_client_key=get("RS_TIKTOK_CLIENT_KEY"),
        tiktok_client_secret=get("RS_TIKTOK_CLIENT_SECRET"),
        x_client_id=get("RS_X_CLIENT_ID"),
        google_ios_client_id=get("RS_GOOGLE_IOS_CLIENT_ID"),
        google_desktop_client_id=get("RS_GOOGLE_DESKTOP_CLIENT_ID"),
        google_desktop_client_secret=get("RS_GOOGLE_DESKTOP_CLIENT_SECRET"),
        tiktok_site_codes=tuple(c.strip() for c in get("RS_TIKTOK_SITE_VERIFICATION").split(",") if c.strip()),
    )


def app_redirect(query: str) -> str:
    """Where the https login redirect sends the browser: the app, with the same query."""
    return f"{APP_CALLBACK}?{query}" if query else APP_CALLBACK


def http_json(method: str, url: str, form: dict[str, str] | None = None) -> dict:
    """One request to a platform; returns its JSON, raising SocialError with its message."""
    data = urllib.parse.urlencode(form).encode() if form is not None else None
    request = urllib.request.Request(url, data=data, method=method)
    if data is not None:
        request.add_header("Content-Type", "application/x-www-form-urlencoded")
    try:
        with urllib.request.urlopen(request, timeout=20) as response:
            return json.loads(response.read() or b"{}")
    except urllib.error.HTTPError as err:
        try:
            body = json.loads(err.read() or b"{}")
        except ValueError:
            body = {}
        raise SocialError(_platform_message(body) or f"The platform answered {err.code}.") from err
    except (urllib.error.URLError, TimeoutError) as err:
        raise SocialError("Could not reach the platform.") from err


def _platform_message(body: dict) -> str | None:
    error = body.get("error")
    if isinstance(error, dict):
        return error.get("message") or error.get("error_user_msg")
    return body.get("error_description") or (error if isinstance(error, str) else None)


def meta_token(social: SocialSettings, code: str, redirect_uri: str) -> dict:
    """Code -> short-lived user token -> long-lived user token (about 60 days)."""
    if not (social.meta_app_id and social.meta_app_secret):
        raise SocialError("Meta is not set up on the server (RS_META_APP_ID, RS_META_APP_SECRET).")
    short = http_json("GET", f"{GRAPH}/oauth/access_token?" + urllib.parse.urlencode({
        "client_id": social.meta_app_id, "client_secret": social.meta_app_secret,
        "redirect_uri": redirect_uri, "code": code}))
    long = http_json("GET", f"{GRAPH}/oauth/access_token?" + urllib.parse.urlencode({
        "grant_type": "fb_exchange_token", "client_id": social.meta_app_id,
        "client_secret": social.meta_app_secret, "fb_exchange_token": short.get("access_token", "")}))
    if not long.get("access_token"):
        raise SocialError("Meta did not return a token.")
    return {"access_token": long["access_token"], "expires_in": long.get("expires_in")}


def tiktok_token(social: SocialSettings, code: str, redirect_uri: str, code_verifier: str | None) -> dict:
    form = {"client_key": social.tiktok_client_key, "client_secret": social.tiktok_client_secret,
            "code": code, "grant_type": "authorization_code", "redirect_uri": redirect_uri}
    if code_verifier:
        form["code_verifier"] = code_verifier
    return _tiktok(social, form)


def tiktok_refresh(social: SocialSettings, refresh_token: str) -> dict:
    return _tiktok(social, {"client_key": social.tiktok_client_key,
                            "client_secret": social.tiktok_client_secret,
                            "grant_type": "refresh_token", "refresh_token": refresh_token})


def _tiktok(social: SocialSettings, form: dict[str, str]) -> dict:
    if not (social.tiktok_client_key and social.tiktok_client_secret):
        raise SocialError("TikTok is not set up on the server (RS_TIKTOK_CLIENT_KEY, RS_TIKTOK_CLIENT_SECRET).")
    reply = http_json("POST", TIKTOK_TOKEN_URL, form)
    if not reply.get("access_token"):
        raise SocialError(_platform_message(reply) or "TikTok did not return a token.")
    keep = ("access_token", "refresh_token", "open_id", "expires_in", "refresh_expires_in", "scope")
    return {k: reply.get(k) for k in keep}


def google_desktop_token(social: SocialSettings, code: str, redirect_uri: str, verifier: str | None) -> dict:
    try:
        uri = urllib.parse.urlparse(redirect_uri)
        valid_callback = (
            uri.scheme == "http" and uri.hostname == "127.0.0.1"
            and not uri.username and not uri.password
            and uri.path == "/oauth2redirect" and not uri.query and not uri.fragment
            and uri.port is not None and 1 <= uri.port <= 65535
        )
    except ValueError:
        valid_callback = False
    if not valid_callback:
        raise SocialError("Invalid desktop callback.")
    if not verifier or not re.fullmatch(r"[A-Za-z0-9._~-]{43,128}", verifier):
        raise SocialError("Missing or invalid PKCE verifier.")
    return _google_desktop(social, {"code": code, "redirect_uri": redirect_uri, "code_verifier": verifier, "grant_type": "authorization_code"})


def google_desktop_refresh(social: SocialSettings, refresh_token: str) -> dict:
    return _google_desktop(social, {"refresh_token": refresh_token, "grant_type": "refresh_token"})


def _google_desktop(social: SocialSettings, values: dict) -> dict:
    if not social.google_desktop_client_id or not social.google_desktop_client_secret:
        raise SocialError("Configure RS_GOOGLE_DESKTOP_CLIENT_ID and RS_GOOGLE_DESKTOP_CLIENT_SECRET on the backend.")
    return http_json("POST", "https://oauth2.googleapis.com/token", {
        **values, "client_id": social.google_desktop_client_id, "client_secret": social.google_desktop_client_secret,
    })
