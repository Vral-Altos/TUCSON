"""Google Calendar API v3 adapter for a single consumer-calendar account."""

from __future__ import annotations

import json
import urllib.error
import urllib.parse
import urllib.request
from typing import Any, Protocol

from tucson_engine.config import settings
from tucson_engine.mcp._oauth_tokens import (
    GoogleSecretManagerStore,
    OAuthClientCredentials,
    RotatingOAuthTokenProvider,
)

GOOGLE_CALENDAR_API_URL = "https://www.googleapis.com/calendar/v3"
GOOGLE_OAUTH_TOKEN_ENDPOINT = "https://oauth2.googleapis.com/token"
GOOGLE_CALENDAR_CLIENT_ID = (
    "407875560717-6ofvjcvi4rmgmfq8m0vlur35dl9ms58p.apps.googleusercontent.com"
)
GOOGLE_CALENDAR_REFRESH_TOKEN_SECRET = "gcp_refresh_token_1"
GOOGLE_CALENDAR_CLIENT_SECRET_SECRET = "tucson-calendar-oauth-client-secret"


class AccessTokenProvider(Protocol):
    def get_access_token(self) -> str: ...


def _calendar_api_url(path: str, query: dict[str, Any] | None = None) -> str:
    url = f"{GOOGLE_CALENDAR_API_URL}{path}"
    if not query:
        return url
    filtered = {
        key: str(value).lower() if isinstance(value, bool) else value
        for key, value in query.items()
        if value is not None
    }
    return f"{url}?{urllib.parse.urlencode(filtered, doseq=True)}" if filtered else url


def _events_path(calendar_id: str) -> str:
    return f"/calendars/{urllib.parse.quote(calendar_id, safe='')}/events"


def _consume_calendar_id(arguments: dict[str, Any]) -> str:
    calendar_id = arguments.pop("calendar_id", None)
    return calendar_id if calendar_id is not None else arguments.pop("calendarId", "primary")


class CalendarClient:
    """Read-only Calendar API wrapper used by Step 2 graph nodes."""

    def __init__(self, token_provider: AccessTokenProvider) -> None:
        self._token_provider = token_provider

    @classmethod
    def from_settings(cls) -> "CalendarClient":
        secret_store = GoogleSecretManagerStore(settings.gcp_project)
        client_secret = secret_store.access_latest(GOOGLE_CALENDAR_CLIENT_SECRET_SECRET).value
        provider = RotatingOAuthTokenProvider(
            GOOGLE_CALENDAR_REFRESH_TOKEN_SECRET,
            OAuthClientCredentials(
                client_id=GOOGLE_CALENDAR_CLIENT_ID,
                client_secret=client_secret,
                token_endpoint=GOOGLE_OAUTH_TOKEN_ENDPOINT,
                token_endpoint_auth_method="client_secret_post",
            ),
            secret_store=secret_store,
            user_agent="TUCSON-Calendar/1.0",
        )
        return cls(provider)

    def list_events(self, **arguments: Any) -> dict[str, Any]:
        calendar_id = _consume_calendar_id(arguments)
        return self._get(_events_path(calendar_id), arguments)

    def get_event(self, event_id: str, *, calendar_id: str = "primary") -> dict[str, Any]:
        path = f"{_events_path(calendar_id)}/{urllib.parse.quote(event_id, safe='')}"
        return self._get(path)

    def list_calendars(self, **arguments: Any) -> dict[str, Any]:
        return self._get("/users/me/calendarList", arguments)

    def search_events(self, query: str, **arguments: Any) -> dict[str, Any]:
        calendar_id = _consume_calendar_id(arguments)
        return self._get(_events_path(calendar_id), {"q": query, **arguments})

    def _get(self, path: str, query: dict[str, Any] | None = None) -> dict[str, Any]:
        url = _calendar_api_url(path, query)
        req = urllib.request.Request(url, method="GET")
        req.add_header("Authorization", f"Bearer {self._token_provider.get_access_token()}")
        req.add_header("Accept", "application/json")
        req.add_header("User-Agent", "TUCSON-Calendar/1.0")
        try:
            with urllib.request.urlopen(req) as response:
                return json.loads(response.read())
        except urllib.error.HTTPError as exc:
            detail = exc.read().decode()
            raise RuntimeError(f"Google Calendar API GET {path} failed: HTTP {exc.code} {detail}") from exc
