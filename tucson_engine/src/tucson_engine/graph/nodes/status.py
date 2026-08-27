"""Read-only literal status-query nodes for Step 2."""

from __future__ import annotations

import logging
from datetime import UTC, datetime, timedelta
from typing import Any, Protocol

from tucson_engine.graph.state import StatusState
from tucson_engine.mcp.notion_client import NOTION_TUCSON_ROOT_ID

logger = logging.getLogger(__name__)

_STATUS_COMMANDS = {"status", "/status", "calendar status", "schedule status"}


class CalendarReader(Protocol):
    def list_events(self, **arguments: Any) -> dict[str, Any]: ...


class NotionReader(Protocol):
    def fetch(self, entity_id: str) -> Any: ...


def is_status_query(message: str) -> bool:
    """Keep Step 2 routing literal until Haiku triage is introduced."""
    return message.strip().casefold() in _STATUS_COMMANDS


def route_request(state: StatusState) -> dict[str, str]:
    return {"route": "status" if is_status_query(state["message"]) else "unsupported"}


def load_status_context(
    state: StatusState,
    *,
    calendar: CalendarReader,
    notion: NotionReader,
    now: datetime | None = None,
) -> dict[str, Any]:
    """Fetch only the live data required for a read-only status response."""
    current_time = now or datetime.now(UTC)
    window_end = current_time + timedelta(days=14)
    result: dict[str, Any] = {"project_state_available": False}

    try:
        payload = calendar.list_events(
            timeMin=current_time.isoformat(),
            timeMax=window_end.isoformat(),
            singleEvents=True,
            orderBy="startTime",
            maxResults=50,
        )
        items = payload.get("items", [])
        result["calendar_events"] = items if isinstance(items, list) else []
    except Exception:  # noqa: BLE001 - external failures must preserve a usable reply
        logger.exception("Calendar status read failed")
        result["calendar_error"] = True

    try:
        # Step 3 has not provisioned a Project Digest or Milestones database.
        # Verify the scoped source is reachable, then deliberately discard raw
        # Notion content rather than passing it into an answer context.
        notion.fetch(NOTION_TUCSON_ROOT_ID)
        result["project_state_available"] = True
    except Exception:  # noqa: BLE001 - external failures must preserve a usable reply
        logger.exception("Notion status read failed")
        result["notion_error"] = True

    return result


def answer_status(state: StatusState) -> dict[str, Any]:
    turn = state.get("turn", 0) + 1
    if state["route"] != "status":
        return {
            "reply": "Only `/status` is available during the read-only integration step. "
            "Scheduling, capture, and undo are not built yet.",
            "turn": turn,
        }

    lines = [_calendar_summary(state), _project_summary(state)]
    return {"reply": "\n".join(lines), "turn": turn}


def _calendar_summary(state: StatusState) -> str:
    if state.get("calendar_error"):
        return "Calendar status is unavailable right now. No changes were made."

    events = state.get("calendar_events", [])
    if not events:
        return "Calendar: no events in the next 14 days."

    formatted = [_format_event(event) for event in events[:5]]
    suffix = "" if len(events) <= 5 else f" (+{len(events) - 5} more)"
    return f"Calendar: {len(events)} event(s) in the next 14 days: " + "; ".join(formatted) + suffix


def _project_summary(state: StatusState) -> str:
    if state.get("notion_error"):
        return "Project status is unavailable because the scoped Notion source could not be reached."
    if state.get("project_state_available"):
        return "Project status: no data yet. Step 3 will provision Milestones and Project Digest."
    return "Project status is unavailable right now."


def _format_event(event: Any) -> str:
    if not isinstance(event, dict):
        return "untitled event"
    start = event.get("start", {})
    if not isinstance(start, dict):
        start = {}
    when = start.get("dateTime") or start.get("date") or "time unavailable"
    title = event.get("summary") or "untitled event"
    return f"{when} {title}"
