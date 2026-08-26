"""Scoped Notion MCP adapter for the TUCSON subtree."""

from __future__ import annotations

import json
import logging
import re
import urllib.request
from dataclasses import dataclass, field
from typing import Any

from tucson_engine.config import settings
from tucson_engine.mcp._oauth_tokens import (
    GoogleSecretManagerStore,
    OAuthClientCredentials,
    RotatingOAuthTokenProvider,
)
from tucson_engine.mcp._streamable_http import StreamableHttpMcpClient

logger = logging.getLogger(__name__)

NOTION_MCP_URL = "https://mcp.notion.com/mcp"
NOTION_TUCSON_ROOT_ID = "3c680c8d-827a-8069-915e-f72b3990b121"
NOTION_SAURON_BLUEPRINT_ID = "3c680c8d-827a-8078-a1b9-fafda657d6b8"
NOTION_TUCSON_ALLOWED_IDS = frozenset(
    {
        NOTION_TUCSON_ROOT_ID,
        NOTION_SAURON_BLUEPRINT_ID,
    }
)
NOTION_CLIENT_ID_SECRET = "tucson-notion-mcp-client-id"
NOTION_REFRESH_TOKEN_SECRET = "tucson-notion-mcp-refresh-token"
_NOTION_IGNORE_ID_KEYS = {"workspace_id", "user_id", "bot_id"}
_UUID_RE = re.compile(r"[0-9a-fA-F]{32}|[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}")
_ANCESTOR_PATH_RE = re.compile(r"<ancestor-path>.*?</ancestor-path>", re.DOTALL)


class NotionScopeViolation(RuntimeError):
    pass


def _normalize_notion_id(value: str) -> str:
    match = _UUID_RE.search(value)
    if match:
        value = match.group(0)
    return value.replace("-", "").lower()


def _extract_notion_ids(value: Any) -> set[str]:
    found: set[str] = set()
    if isinstance(value, dict):
        for child_key, child_value in value.items():
            if child_key in _NOTION_IGNORE_ID_KEYS:
                continue
            found.update(_extract_notion_ids(child_value))
        return found

    if isinstance(value, list):
        for item in value:
            found.update(_extract_notion_ids(item))
        return found

    if not isinstance(value, str):
        return found

    # Notion includes non-readable ancestor references as page metadata. They
    # do not grant access and are not valid TUCSON fetch targets.
    without_ancestor_metadata = _ANCESTOR_PATH_RE.sub("", value)
    for match in _UUID_RE.findall(without_ancestor_metadata):
        found.add(_normalize_notion_id(match))
    return found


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


def _discover_notion_token_endpoint() -> str:
    headers = {
        "User-Agent": "TUCSON-Notion/1.0",
        "Accept": "application/json",
    }
    with urllib.request.urlopen(
        urllib.request.Request(
            "https://mcp.notion.com/.well-known/oauth-protected-resource/mcp",
            headers=headers,
        )
    ) as resp:
        protected_resource = json.loads(resp.read())
    auth_server = protected_resource["authorization_servers"][0].rstrip("/")
    with urllib.request.urlopen(
        urllib.request.Request(
            f"{auth_server}/.well-known/oauth-authorization-server",
            headers=headers,
        )
    ) as resp:
        auth_metadata = json.loads(resp.read())
    return auth_metadata["token_endpoint"]


@dataclass
class NotionScope:
    allowed_ids: set[str] = field(default_factory=set)

    def __post_init__(self) -> None:
        self.allowed_ids = {_normalize_notion_id(value) for value in self.allowed_ids}

    def assert_request_allowed(self, entity_id: str) -> None:
        normalized = _normalize_notion_id(entity_id)
        if normalized not in self.allowed_ids:
            raise NotionScopeViolation(f"Notion request escaped TUCSON scope: {entity_id}")

    def assert_payload_allowed(self, payload: Any) -> None:
        payload_ids = _extract_notion_ids(payload)
        disallowed = sorted(payload_ids - self.allowed_ids)
        if disallowed:
            raise NotionScopeViolation(
                "Notion response escaped TUCSON scope: " + ", ".join(disallowed)
            )


class NotionClient:
    def __init__(
        self,
        transport: StreamableHttpMcpClient,
        *,
        scope: NotionScope | None = None,
    ) -> None:
        self._transport = transport
        self._scope = scope or NotionScope(set(NOTION_TUCSON_ALLOWED_IDS))

    @classmethod
    def from_settings(cls) -> "NotionClient":
        secret_store = GoogleSecretManagerStore(settings.gcp_project)
        client_id = secret_store.access_latest(NOTION_CLIENT_ID_SECRET).value
        provider = RotatingOAuthTokenProvider(
            NOTION_REFRESH_TOKEN_SECRET,
            OAuthClientCredentials(
                client_id=client_id,
                token_endpoint=_discover_notion_token_endpoint(),
            ),
            secret_store=secret_store,
            user_agent="Mozilla/5.0 (compatible; TUCSON-Notion/1.0)",
        )
        transport = StreamableHttpMcpClient(
            NOTION_MCP_URL,
            provider,
            user_agent="Mozilla/5.0 (compatible; TUCSON-Notion/1.0)",
        )
        return cls(transport)

    def list_tools(self) -> dict[str, Any]:
        return self._transport.list_tools()

    def fetch(self, entity_id: str) -> Any:
        if entity_id != "self":
            self._scope.assert_request_allowed(entity_id)
        result = self._transport.call_tool("notion-fetch", {"id": entity_id})
        payload = _tool_payload(result)
        if result.get("isError"):
            raise RuntimeError(f"Notion MCP fetch failed: {payload}")
        if entity_id != "self":
            self._scope.assert_payload_allowed(payload)
        return payload

    def search(self, query: str, **arguments: Any) -> Any:
        result = self._transport.call_tool("notion-search", {"query": query, **arguments})
        payload = _tool_payload(result)
        if result.get("isError"):
            raise RuntimeError(f"Notion MCP search failed: {payload}")
        self._scope.assert_payload_allowed(payload)
        return payload

    def guarded_fetch(self, entity_id: str) -> Any:
        try:
            return self.fetch(entity_id)
        except NotionScopeViolation:
            logger.exception("Blocked out-of-scope Notion fetch for %s", entity_id)
            raise
