from typing import Any, TypedDict


class HelloState(TypedDict):
    """Minimal graph state for the Step 1 skeleton.

    Not the real TUCSON graph state (AGENTS.md §6) — this only exists to
    prove the deploy loop: Cloud Run -> LangGraph -> Firestore checkpointer
    -> back out, with state surviving across turns on the same thread_id.
    """

    message: str
    reply: str
    turn: int


class StatusState(TypedDict, total=False):
    """State required by the narrow Step 2 status-query graph."""

    message: str
    route: str
    calendar_events: list[dict[str, Any]]
    calendar_error: bool
    project_state_available: bool
    notion_error: bool
    reply: str
    turn: int
