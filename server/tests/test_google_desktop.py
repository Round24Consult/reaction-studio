import pytest
from app.social import SocialSettings, SocialError, google_desktop_token, google_desktop_refresh


def test_desktop_secrets_not_in_public_config():
    settings = SocialSettings(google_desktop_client_id="public", google_desktop_client_secret="secret")
    assert settings.public_config()["youtube_desktop"] is True
    assert "secret" not in str(settings.public_config())


@pytest.mark.parametrize("uri", ["https://evil.example/oauth2redirect", "http://127.0.0.1:80/other", "http://user@127.0.0.1:80/oauth2redirect"])
def test_desktop_rejects_redirect(uri):
    with pytest.raises(SocialError):
        google_desktop_token(SocialSettings(), "code", uri, "v" * 43)


def test_desktop_exchange(monkeypatch):
    calls = []
    monkeypatch.setattr("app.social.http_json", lambda method, url, form: calls.append(form) or {"access_token": "token"})
    settings = SocialSettings(google_desktop_client_id="public", google_desktop_client_secret="secret")
    google_desktop_token(settings, "code", "http://127.0.0.1:1234/oauth2redirect", "v" * 43)
    google_desktop_refresh(settings, "refresh")
    assert calls[0]["code_verifier"] == "v" * 43
    assert calls[1]["grant_type"] == "refresh_token"


@pytest.mark.parametrize("uri", [
    "http://127.0.0.1:invalid/oauth2redirect", "http://127.0.0.1:65536/oauth2redirect",
    "http://127.0.0.1:0/oauth2redirect", "http://[broken/oauth2redirect",
    "http://127.0.0.1/oauth2redirect", "http://127.0.0.1:1234/oauth2redirect?x=1",
])
def test_malformed_redirect_is_a_handled_error(uri):
    with pytest.raises(SocialError, match="Invalid desktop callback"):
        google_desktop_token(SocialSettings(), "dummy-code", uri, "v" * 43)


@pytest.mark.parametrize("verifier", [None, "short", "v" * 129, "!" * 43])
def test_invalid_pkce_is_rejected(verifier):
    with pytest.raises(SocialError, match="PKCE"):
        google_desktop_token(SocialSettings(), "dummy-code", "http://127.0.0.1:1234/oauth2redirect", verifier)


def test_desktop_routes_require_authentication(client):
    for route, body in [
        ("token", {"code": "dummy-code", "redirect_uri": "http://127.0.0.1:1234/oauth2redirect", "code_verifier": "v" * 43}),
        ("refresh", {"refresh_token": "dummy-refresh"}),
    ]:
        assert client.post(f"/v1/social/google-desktop/{route}", json=body).status_code == 401


def test_desktop_config_and_exchange_routes(settings, fake_ydl, monkeypatch):
    from dataclasses import replace
    from fastapi.testclient import TestClient
    from app.main import create_app
    from app.social import load_social
    from conftest import AUTH

    social = load_social({"RS_GOOGLE_DESKTOP_CLIENT_ID": "dummy-desktop-id",
                          "RS_GOOGLE_DESKTOP_CLIENT_SECRET": "dummy-desktop-secret"})
    forms = []
    monkeypatch.setattr("app.social.http_json", lambda method, url, form: forms.append(form) or {"access_token": "dummy-access"})
    with TestClient(create_app(replace(settings, social=social), background=False)) as api:
        config = api.get("/v1/social/config", headers=AUTH)
        assert config.json()["youtube_desktop"] is True
        assert config.json()["google_desktop_client_id"] == "dummy-desktop-id"
        assert "dummy-desktop-secret" not in config.text
        exchange = api.post("/v1/social/google-desktop/token", headers=AUTH, json={
            "code": "dummy-code", "redirect_uri": "http://127.0.0.1:1234/oauth2redirect", "code_verifier": "v" * 43})
        assert exchange.status_code == 200
        assert exchange.json() == {"access_token": "dummy-access"}
        refresh = api.post("/v1/social/google-desktop/refresh", headers=AUTH, json={"refresh_token": "dummy-refresh"})
        assert refresh.status_code == 200
        assert forms[0]["client_secret"] == "dummy-desktop-secret"
        assert forms[1]["refresh_token"] == "dummy-refresh"
