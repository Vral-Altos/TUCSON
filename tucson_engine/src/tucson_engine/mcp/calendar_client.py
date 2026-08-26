"""Read-only Google Calendar MCP adapter for Step 2."""

from __future__ import annotations

import json
from typing import Any

from tucson_engine.config import settings
from tucson_engine.mcp._oauth_tokens import (
    GoogleSecretManagerStore,
    OAuthClientCredentials,
    RotatingOAuthTokenProvider,
)
from tucson_engine.mcp._streamable_http import StreamableHttpMcpClient

GOOGLE_CALENDAR_MCP_URL = "https://calendarmcp.googleapis.com/mcp/v1"
GOOGLE_OAUTH_TOKEN_ENDPOINT = "https://oauth2.googleapis.com/token"
GOOGLE_CALENDAR_CLIENT_ID = (
    "407875560717-6ofvjcvi4rmgmfq8m0vlur35dl9ms58p.apps.googleusercontent.com"
)
GOOGLE_CALENDAR_REFRESH_TOKEN_SECRET = "gcp_refresh_token_1"
GOOGLE_CALENDAR_CLIENT_SECRET_SECRET = "tucson-calendar-oauth-client-secret"


def _tool_payload(result: dict[str, Any]) -> Any:
    if "structuredContent" in result:
        return result["structuredContent"]

    content = result.get("content", [])
    texts = [block["text"] for block in content if block.get("type") == "text" and "text" in block]
    if len(texts) == 1:
        try:
            return json.loads(texts[0])
        except json.JSONDecodeError:
            return texts[0]
    if texts:
        return texts
    return result


class CalendarClient:
    def __init__(self, transport: StreamableHttpMcpClient) -> None:
        self._transport = transport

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
        transport = StreamableHttpMcpClient(
            GOOGLE_CALENDAR_MCP_URL,
            provider,
            user_agent="TUCSON-Calendar/1.0",
        )
        return cls(transport)

    def list_tools(self) -> dict[str, Any]:
        return self._transport.list_tools()

    def list_events(self, **arguments: Any) -> Any:
        return self._call("list_events", arguments)

    def get_event(self, event_id: str, *, calendar_id: str | None = None) -> Any:
        arguments: dict[str, Any] = {"eventId": event_id}
        if calendar_id:
            arguments["calendarId"] = calendar_id
        return self._call("get_event", arguments)

    def list_calendars(self) -> Any:
        return self._call("list_calendars", {})

    def search_events(self, query: str, **arguments: Any) -> Any:
        return self._call("search_events", {"query": query, **arguments})

    def _call(self, tool_name: str, arguments: dict[str, Any]) -> Any:
        result = self._transport.call_tool(tool_name, arguments)
        if result.get("isError"):
            detail = _tool_payload(result)
            raise RuntimeError(f"Calendar MCP tool {tool_name} failed: {detail}")
        return _tool_payload(result)
