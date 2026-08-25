from typing import TypedDict


class HelloState(TypedDict):
    """Minimal graph state for the Step 1 skeleton.

    Not the real TUCSON graph state (AGENTS.md §6) — this only exists to
    prove the deploy loop: Cloud Run -> LangGraph -> Firestore checkpointer
    -> back out, with state surviving across turns on the same thread_id.
    """

    message: str
    reply: str
    turn: int
