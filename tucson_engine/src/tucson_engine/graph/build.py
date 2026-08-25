from langgraph.checkpoint.base import BaseCheckpointSaver
from langgraph.graph import StateGraph

from tucson_engine.graph.nodes.hello import hello
from tucson_engine.graph.state import HelloState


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
