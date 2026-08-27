from langgraph.checkpoint.base import BaseCheckpointSaver
from langgraph.graph import StateGraph

from tucson_engine.graph.nodes.hello import hello
from tucson_engine.graph.nodes.status import (
    CalendarReader,
    NotionReader,
    answer_status,
    load_status_context,
    route_request,
)
from tucson_engine.graph.state import HelloState, StatusState


def build_hello_graph(checkpointer: BaseCheckpointSaver):
    """Step 1 skeleton graph: ingest -> hello -> END.

    Replaced in Step 4+ by the real scope-escalation graph (AGENTS.md §6).
    Exists only to prove Cloud Run + LangGraph + the custom Firestore
    checkpointer work together end to end.
    """
    builder = StateGraph(HelloState)
    builder.add_node("hello", hello)
    builder.set_entry_point("hello")
    builder.set_finish_point("hello")
    return builder.compile(checkpointer=checkpointer)


def build_status_graph(
    checkpointer: BaseCheckpointSaver,
    *,
    calendar: CalendarReader,
    notion: NotionReader,
):
    """Step 2 graph: literal status command -> live context -> answer."""
    builder = StateGraph(StatusState)
    builder.add_node("route_request", route_request)
    builder.add_node(
        "load_status_context",
        lambda state: load_status_context(state, calendar=calendar, notion=notion),
    )
    builder.add_node("answer_status", answer_status)
    builder.set_entry_point("route_request")
    builder.add_conditional_edges(
        "route_request",
        lambda state: state["route"],
        {"status": "load_status_context", "unsupported": "answer_status"},
    )
    builder.add_edge("load_status_context", "answer_status")
    builder.set_finish_point("answer_status")
    return builder.compile(checkpointer=checkpointer)
