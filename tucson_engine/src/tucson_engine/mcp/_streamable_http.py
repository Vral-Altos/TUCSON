"""Minimal MCP-over-HTTP transport for the hosted servers TUCSON uses."""

from __future__ import annotations

import json
import urllib.error
import urllib.request
from dataclasses import dataclass
from itertools import count
from typing import Any, Protocol


class AccessTokenProvider(Protocol):
    def get_access_token(self) -> str: ...


@dataclass
class McpRequestError(RuntimeError):
    message: str
    status_code: int | None = None
    payload: Any | None = None

    def __str__(self) -> str:
        if self.status_code is None:
            return self.message
        return f"HTTP {self.status_code}: {self.message}"


class StreamableHttpMcpClient:
    def __init__(
        self,
        server_url: str,
        token_provider: AccessTokenProvider,
        *,
        protocol_version: str = "2025-06-18",
        user_agent: str = "TUCSON-MCP/1.0",
        client_name: str = "tucson-engine",
        client_version: str = "0.1.0",
    ) -> None:
        self._server_url = server_url
        self._token_provider = token_provider
        self._protocol_version = protocol_version
        self._user_agent = user_agent
        self._client_name = client_name
        self._client_version = client_version
        self._initialized = False
        self._session_id: str | None = None
        self._ids = count(1)

    def list_tools(self) -> dict[str, Any]:
        return self.request("tools/list")

    def call_tool(self, name: str, arguments: dict[str, Any]) -> dict[str, Any]:
        return self.request("tools/call", {"name": name, "arguments": arguments})

    def request(self, method: str, params: dict[str, Any] | None = None) -> dict[str, Any]:
        if not self._initialized and method != "initialize":
            self.initialize()

        payload: dict[str, Any] = {
            "jsonrpc": "2.0",
            "id": next(self._ids),
            "method": method,
        }
        if params is not None:
            payload["params"] = params
        response = self._post(payload, expect_response=True)
        if "error" in response:
            error = response["error"]
            raise McpRequestError(
                message=error.get("message", f"MCP request failed: {method}"),
                payload=error,
            )
        return response["result"]

    def initialize(self) -> None:
        if self._initialized:
            return

        response = self._post(
            {
                "jsonrpc": "2.0",
                "id": next(self._ids),
                "method": "initialize",
                "params": {
                    "protocolVersion": self._protocol_version,
                    "capabilities": {},
                    "clientInfo": {
                        "name": self._client_name,
                        "version": self._client_version,
                    },
                },
            },
            expect_response=True,
        )
        result = response["result"]
        self._protocol_version = result.get("protocolVersion", self._protocol_version)
        self._post(
            {
                "jsonrpc": "2.0",
                "method": "notifications/initialized",
            },
            expect_response=False,
        )
        self._initialized = True

    def _post(self, payload: dict[str, Any], *, expect_response: bool) -> dict[str, Any]:
        data = json.dumps(payload).encode()
        req = urllib.request.Request(self._server_url, data=data, method="POST")
        req.add_header("Authorization", f"Bearer {self._token_provider.get_access_token()}")
        req.add_header("Content-Type", "application/json")
        req.add_header("Accept", "application/json, text/event-stream")
        req.add_header("MCP-Protocol-Version", self._protocol_version)
        req.add_header("User-Agent", self._user_agent)
        if self._session_id:
            req.add_header("Mcp-Session-Id", self._session_id)

        try:
            with urllib.request.urlopen(req) as resp:
                if resp.headers.get("Mcp-Session-Id"):
                    self._session_id = resp.headers["Mcp-Session-Id"]
                raw = resp.read().decode()
                if not expect_response or not raw.strip():
                    return {}
                return self._decode_body(raw, resp.headers.get("Content-Type", ""))
        except urllib.error.HTTPError as exc:
            raw = exc.read().decode()
            decoded: Any = None
            if raw.strip():
                try:
                    decoded = self._decode_body(raw, exc.headers.get("Content-Type", ""))
                except Exception:  # noqa: BLE001 - fallback to raw text in the raised error
                    decoded = raw
            message = raw or exc.reason
            if isinstance(decoded, dict) and "error" in decoded:
                message = decoded["error"].get("message", message)
            raise McpRequestError(message=message, status_code=exc.code, payload=decoded) from exc

    def _decode_body(self, raw: str, content_type: str) -> dict[str, Any]:
        if "text/event-stream" not in content_type:
            return json.loads(raw)

        event_lines: list[str] = []
        payloads: list[str] = []
        for line in raw.splitlines():
            if not line.strip():
                if event_lines:
                    payloads.append("\n".join(event_lines))
                    event_lines = []
                continue
            if line.startswith("data:"):
                event_lines.append(line[5:].strip())
        if event_lines:
            payloads.append("\n".join(event_lines))

        if not payloads:
            raise ValueError("SSE response contained no data frame")
        for payload in payloads:
            try:
                return json.loads(payload)
            except json.JSONDecodeError:
                continue
        raise ValueError("SSE response contained no JSON data frame")
