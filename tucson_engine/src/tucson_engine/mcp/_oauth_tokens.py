"""Shared OAuth token lifecycle for hosted MCP servers.

Both the Google Calendar and Notion hosted MCP servers are OAuth-only, and
Notion rotates refresh tokens on redemption. This module centralizes the
one safe pattern for TUCSON: read the current refresh token from Secret
Manager, redeem it, synchronously persist any rotated refresh token before
the access token is used, then destroy superseded secret versions.
"""

from __future__ import annotations

import base64
import json
import logging
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
from dataclasses import dataclass
from typing import Any, Callable, Protocol

import google.auth
from google.auth.transport.requests import Request as GoogleAuthRequest

logger = logging.getLogger(__name__)

_SECRET_MANAGER_API = "https://secretmanager.googleapis.com/v1"
_CLOUD_PLATFORM_SCOPE = "https://www.googleapis.com/auth/cloud-platform"


@dataclass(frozen=True)
class OAuthClientCredentials:
    client_id: str
    token_endpoint: str
    token_endpoint_auth_method: str = "none"
    client_secret: str | None = None


@dataclass(frozen=True)
class OAuthAccessToken:
    access_token: str
    token_type: str
    expires_at: float


@dataclass(frozen=True)
class SecretValue:
    version_name: str
    value: str


@dataclass(frozen=True)
class SecretVersionMetadata:
    name: str
    state: str | None = None


class SecretStore(Protocol):
    def access_latest(self, secret_name: str) -> SecretValue: ...

    def add_version(self, secret_name: str, value: str) -> SecretVersionMetadata: ...

    def list_versions(self, secret_name: str) -> list[SecretVersionMetadata]: ...

    def destroy_version(self, version_name: str) -> None: ...


TokenExchange = Callable[[str], dict[str, Any]]
TimeFn = Callable[[], float]


class GoogleSecretManagerStore:
    """Minimal Secret Manager REST client backed by ADC."""

    def __init__(
        self,
        project_id: str,
        *,
        user_agent: str = "TUCSON-OAuth/1.0",
        timeout_seconds: float = 30.0,
    ) -> None:
        self._project_id = project_id
        self._user_agent = user_agent
        self._timeout_seconds = timeout_seconds
        self._creds, _ = google.auth.default(scopes=[_CLOUD_PLATFORM_SCOPE])

    def access_latest(self, secret_name: str) -> SecretValue:
        resource = self._secret_resource(secret_name)
        payload = self._request_json("GET", f"{resource}/versions/latest:access")
        encoded = payload["payload"]["data"]
        value = base64.b64decode(encoded).decode()
        return SecretValue(version_name=payload["name"], value=value)

    def add_version(self, secret_name: str, value: str) -> SecretVersionMetadata:
        resource = self._secret_resource(secret_name)
        payload = self._request_json(
            "POST",
            f"{resource}:addVersion",
            {
                "payload": {
                    "data": base64.b64encode(value.encode()).decode(),
                }
            },
        )
        return SecretVersionMetadata(name=payload["name"], state=payload.get("state"))

    def list_versions(self, secret_name: str) -> list[SecretVersionMetadata]:
        resource = self._secret_resource(secret_name)
        page_token: str | None = None
        versions: list[SecretVersionMetadata] = []
        while True:
            query = {"pageSize": 100}
            if page_token:
                query["pageToken"] = page_token
            url = f"{resource}/versions?{urllib.parse.urlencode(query)}"
            payload = self._request_json("GET", url)
            versions.extend(
                SecretVersionMetadata(name=item["name"], state=item.get("state"))
                for item in payload.get("versions", [])
            )
            page_token = payload.get("nextPageToken")
            if not page_token:
                return versions

    def destroy_version(self, version_name: str) -> None:
        self._request_json("POST", f"{_SECRET_MANAGER_API}/{version_name}:destroy", {})

    def _secret_resource(self, secret_name: str) -> str:
        return f"{_SECRET_MANAGER_API}/projects/{self._project_id}/secrets/{secret_name}"

    def _request_json(self, method: str, url: str, body: dict[str, Any] | None = None) -> dict[str, Any]:
        self._creds.refresh(GoogleAuthRequest())
        data = None if body is None else json.dumps(body).encode()
        req = urllib.request.Request(url, data=data, method=method)
        req.add_header("Authorization", f"Bearer {self._creds.token}")
        req.add_header("Accept", "application/json")
        req.add_header("User-Agent", self._user_agent)
        if body is not None:
            req.add_header("Content-Type", "application/json")

        with urllib.request.urlopen(req, timeout=self._timeout_seconds) as resp:
            return json.loads(resp.read())


class RotatingOAuthTokenProvider:
    """Caches access tokens and safely persists refresh-token rotations."""

    def __init__(
        self,
        refresh_token_secret_name: str,
        credentials: OAuthClientCredentials,
        *,
        secret_store: SecretStore,
        user_agent: str = "TUCSON-OAuth/1.0",
        expiry_skew_seconds: int = 60,
        token_exchange: TokenExchange | None = None,
        time_fn: TimeFn = time.time,
    ) -> None:
        self._refresh_token_secret_name = refresh_token_secret_name
        self._credentials = credentials
        self._secret_store = secret_store
        self._user_agent = user_agent
        self._expiry_skew_seconds = expiry_skew_seconds
        self._time_fn = time_fn
        self._token_exchange = token_exchange or self._exchange_refresh_token
        self._lock = threading.Lock()
        self._cached_token: OAuthAccessToken | None = None

    def get_access_token(self) -> str:
        return self.get_token().access_token

    def get_token(self) -> OAuthAccessToken:
        with self._lock:
            now = self._time_fn()
            if self._cached_token and now < self._cached_token.expires_at - self._expiry_skew_seconds:
                return self._cached_token

            current = self._secret_store.access_latest(self._refresh_token_secret_name)
            payload = self._token_exchange(current.value)

            rotated_refresh = payload.get("refresh_token")
            if rotated_refresh and rotated_refresh != current.value:
                newest = self._secret_store.add_version(
                    self._refresh_token_secret_name,
                    rotated_refresh,
                )
                self._destroy_superseded_versions(keep_version_name=newest.name)

            expires_in = int(payload.get("expires_in", 3600))
            self._cached_token = OAuthAccessToken(
                access_token=payload["access_token"],
                token_type=payload.get("token_type", "Bearer"),
                expires_at=now + expires_in,
            )
            return self._cached_token

    def _exchange_refresh_token(self, refresh_token: str) -> dict[str, Any]:
        body = {
            "client_id": self._credentials.client_id,
            "refresh_token": refresh_token,
            "grant_type": "refresh_token",
        }
        headers = {
            "User-Agent": self._user_agent,
            "Accept": "application/json",
        }
        if self._credentials.client_secret and self._credentials.token_endpoint_auth_method == "client_secret_post":
            body["client_secret"] = self._credentials.client_secret

        data = urllib.parse.urlencode(body).encode()
        req = urllib.request.Request(
            self._credentials.token_endpoint,
            data=data,
            method="POST",
            headers=headers,
        )
        req.add_header("Content-Type", "application/x-www-form-urlencoded")
        if self._credentials.client_secret and self._credentials.token_endpoint_auth_method == "client_secret_basic":
            raw = f"{self._credentials.client_id}:{self._credentials.client_secret}".encode()
            req.add_header("Authorization", f"Basic {base64.b64encode(raw).decode()}")

        try:
            with urllib.request.urlopen(req) as resp:
                return json.loads(resp.read())
        except urllib.error.HTTPError as exc:
            detail = exc.read().decode()
            raise RuntimeError(
                f"Token refresh failed for {self._refresh_token_secret_name}: "
                f"HTTP {exc.code} {detail}"
            ) from exc

    def _destroy_superseded_versions(self, *, keep_version_name: str) -> None:
        for version in self._secret_store.list_versions(self._refresh_token_secret_name):
            if version.name == keep_version_name:
                continue
            if version.state and version.state.upper() == "DESTROYED":
                continue
            try:
                self._secret_store.destroy_version(version.name)
            except Exception as exc:  # noqa: BLE001 - rotation safety matters more than cleanup
                logger.warning("Failed to destroy superseded secret version %s: %s", version.name, exc)
