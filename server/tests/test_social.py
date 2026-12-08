from __future__ import annotations

from dataclasses import replace

import pytest
from fastapi.testclient import TestClient

from app import social
from app.config import load_settings
from app.main import create_app
from app.social import SocialError, SocialSettings, load_social
from conftest import AUTH

CONFIGURED = SocialSettings(
    public_url="https://rv24.example.com/",
    meta_app_id="111", meta_app_secret="meta-secret", meta_config_id="cfg-1",
    tiktok_client_key="tk-key", tiktok_client_secret="tk-secret",
    x_client_id="x-id", google_ios_client_id="g-id.apps.googleusercontent.com",
)


@pytest.fixture
def social_client(settings, fake_ydl):
    app = create_app(replace(settings, social=CONFIGURED), background=False)
    with TestClient(app) as c:
        yield c


def test_settings_read_ids_and_secrets_and_render_url(tmp_path):
    s = load_settings(tmp_path / ".env", {"RS_TOKEN": "t", "RENDER_EXTERNAL_URL": "https://x.onrender.com",
                                         "RS_META_APP_ID": " 42 ", "RS_META_APP_SECRET": "s"})
    assert s.social.public_url == "https://x.onrender.com"
    assert s.social.redirect_uri == "https://x.onrender.com/oauth/callback"
    assert s.social.meta_app_id == "42"
    assert load_social({"RS_PUBLIC_URL": "https://mine", "RENDER_EXTERNAL_URL": "https://r"}).public_url == "https://mine"


def test_config_lists_public_ids_and_never_secrets(social_client):
    r = social_client.get("/v1/social/config", headers=AUTH)
    assert r.status_code == 200
    body = r.json()
    assert body["redirect_uri"] == "https://rv24.example.com/oauth/callback"
    assert body["meta_app_id"] == "111" and body["meta"] is True and body["meta_config_id"] == "cfg-1"
    assert body["tiktok"] is True and body["x"] is True and body["youtube"] is True
    assert "secret" not in r.text


def test_unconfigured_platforms_are_off(client):
    body = client.get("/v1/social/config", headers=AUTH).json()
    assert not any(body[k] for k in ("meta", "tiktok", "x", "youtube"))


def test_social_routes_need_the_token(social_client):
    assert social_client.get("/v1/social/config").status_code == 401
    assert social_client.post("/v1/social/meta/token", json={"code": "c", "redirect_uri": "r"}).status_code == 401


def test_login_redirect_hands_the_query_to_the_app(social_client):
    r = social_client.get("/oauth/callback?code=abc%2B1&state=meta-xyz", follow_redirects=False)
    assert r.status_code == 302
    assert r.headers["location"] == "rv24://oauth?code=abc%2B1&state=meta-xyz"
    assert social_client.get("/oauth/callback", follow_redirects=False).headers["location"] == "rv24://oauth"


def test_meta_code_becomes_a_long_lived_token(social_client, monkeypatch):
    calls = []

    def fake(method, url, form=None):
        calls.append(url)
        return {"access_token": "short"} if "code=" in url else {"access_token": "long", "expires_in": 5184000}

    monkeypatch.setattr(social, "http_json", fake)
    r = social_client.post("/v1/social/meta/token", headers=AUTH,
                           json={"code": "the-code", "redirect_uri": "https://rv24.example.com/oauth/callback"})
    assert r.status_code == 200
    assert r.json() == {"access_token": "long", "expires_in": 5184000}
    assert "client_secret=meta-secret" in calls[0] and "code=the-code" in calls[0]
    assert "fb_exchange_token=short" in calls[1]


def test_tiktok_login_and_refresh_send_the_secret(social_client, monkeypatch):
    forms = []

    def fake(method, url, form=None):
        forms.append(form)
        return {"access_token": "a", "refresh_token": "r", "open_id": "o", "expires_in": 86400, "extra": 1}

    monkeypatch.setattr(social, "http_json", fake)
    r = social_client.post("/v1/social/tiktok/token", headers=AUTH,
                           json={"code": "c", "redirect_uri": "u", "code_verifier": "v"})
    assert r.status_code == 200 and r.json()["refresh_token"] == "r" and "extra" not in r.json()
    assert forms[0]["client_secret"] == "tk-secret" and forms[0]["code_verifier"] == "v"
    r = social_client.post("/v1/social/tiktok/refresh", headers=AUTH, json={"refresh_token": "r"})
    assert r.status_code == 200 and forms[1]["grant_type"] == "refresh_token"


def test_platform_errors_reach_the_app(social_client, monkeypatch):
    def fake(method, url, form=None):
        raise SocialError("Invalid verification code format.")

    monkeypatch.setattr(social, "http_json", fake)
    r = social_client.post("/v1/social/meta/token", headers=AUTH, json={"code": "c", "redirect_uri": "u"})
    assert r.status_code == 502 and r.json()["detail"] == "Invalid verification code format."


def test_missing_secrets_are_explained(client):
    r = client.post("/v1/social/tiktok/token", headers=AUTH, json={"code": "c", "redirect_uri": "u"})
    assert r.status_code == 502 and "RS_TIKTOK_CLIENT_SECRET" in r.json()["detail"]


def test_privacy_and_terms_pages_are_public(client):
    privacy = client.get("/privacy")
    assert privacy.status_code == 200 and privacy.headers["content-type"].startswith("text/html")
    assert "Privacy Policy" in privacy.text and "2 hours" in privacy.text and "video.upload" in privacy.text
    terms = client.get("/terms")
    assert terms.status_code == 200 and "Terms of Service" in terms.text


def test_home_page_is_public(client):
    r = client.get("/")
    assert r.status_code == 200 and "RV24" in r.text and "/privacy" in r.text


def test_tiktok_site_verification_file(settings, fake_ydl):
    app = create_app(replace(settings, social=replace(CONFIGURED, tiktok_site_codes=("Abc123",))), background=False)
    with TestClient(app) as c:
        r = c.get("/tiktokAbc123.txt")
        assert r.status_code == 200 and r.text == "tiktok-developers-site-verification=Abc123"
        assert c.get("/tiktokOther.txt").status_code == 404


def test_tiktok_site_codes_are_read_from_the_environment():
    assert load_social({"RS_TIKTOK_SITE_VERIFICATION": " a1, b2 ,"}).tiktok_site_codes == ("a1", "b2")
