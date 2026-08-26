import pytest

from tucson_engine.mcp.notion_client import (
    NOTION_TUCSON_ROOT_ID,
    NotionClient,
    NotionScope,
    NotionScopeViolation,
)


class _FakeTransport:
    def __init__(self, result):
        self.result = result
        self.calls: list[tuple[str, dict]] = []

    def call_tool(self, name: str, arguments: dict):
        self.calls.append((name, arguments))
        return self.result

    def list_tools(self) -> dict:
        return {}


def test_fetch_blocks_out_of_scope_page_before_network_call():
    transport = _FakeTransport({"content": []})
    client = NotionClient(transport, scope=NotionScope({NOTION_TUCSON_ROOT_ID}))

    with pytest.raises(NotionScopeViolation):
        client.fetch("bb4f82f15b7a41339fc5b892e74b76eb")

    assert transport.calls == []


def test_search_raises_when_response_contains_out_of_scope_identifier():
    payload = {
        "content": [
            {
                "type": "text",
                "text": '{"results":[{"id":"3c680c8d-827a-8069-915e-f72b3990b121"},{"id":"bb4f82f1-5b7a-4133-9fc5-b892e74b76eb"}]}',
            }
        ]
    }
    transport = _FakeTransport(payload)
    client = NotionClient(transport, scope=NotionScope({NOTION_TUCSON_ROOT_ID}))

    with pytest.raises(NotionScopeViolation):
        client.search("project status")


def test_fetch_raises_when_raw_tool_text_contains_out_of_scope_page_url():
    payload = {
        "content": [
            {
                "type": "text",
                "text": (
                    '<page url="https://app.notion.com/p/'
                    'bb4f82f15b7a41339fc5b892e74b76eb">Outside TUCSON</page>'
                ),
            }
        ]
    }
    transport = _FakeTransport(payload)
    client = NotionClient(transport, scope=NotionScope({NOTION_TUCSON_ROOT_ID}))

    with pytest.raises(NotionScopeViolation):
        client.fetch(NOTION_TUCSON_ROOT_ID)


def test_fetch_ignores_non_readable_ancestor_metadata_but_not_requests():
    payload = {
        "content": [
            {
                "type": "text",
                "text": (
                    '<page url="https://app.notion.com/p/'
                    '3c680c8d827a8069915ef72b3990b121">'
                    "<ancestor-path>"
                    '<parent-page url="https://app.notion.com/p/'
                    'bb4f82f15b7a41339fc5b892e74b76eb"/>'
                    "</ancestor-path>"
                    "<content>Within TUCSON</content>"
                    "</page>"
                ),
            }
        ]
    }
    transport = _FakeTransport(payload)
    client = NotionClient(transport, scope=NotionScope({NOTION_TUCSON_ROOT_ID}))

    assert isinstance(client.fetch(NOTION_TUCSON_ROOT_ID), str)

    with pytest.raises(NotionScopeViolation):
        client.fetch("bb4f82f1-5b7a-4133-9fc5-b892e74b76eb")
