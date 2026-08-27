from datetime import UTC, datetime

from langgraph.checkpoint.memory import InMemorySaver

from tucson_engine.graph import build_status_graph
from tucson_engine.graph.nodes.status import (
    answer_status,
    is_status_query,
    load_status_context,
)


class EmptyCalendar:
    def __init__(self):
        self.calls = []

    def list_events(self, **arguments):
        self.calls.append(arguments)
        return {"items": []}


class ReachableNotion:
    def __init__(self):
        self.calls = []

    def fetch(self, entity_id):
        self.calls.append(entity_id)
        return None


def test_status_query_uses_the_explicit_literal_commands_only():
    assert is_status_query("/status")
    assert is_status_query("calendar status")
    assert not is_status_query("move gym to 8")


def test_status_query_reports_real_empty_sources_without_fabricating_data():
    state = {"message": "/status", "route": "status"}
    context = load_status_context(
        state,
        calendar=EmptyCalendar(),
        notion=ReachableNotion(),
        now=datetime(2026, 8, 27, tzinfo=UTC),
    )

    result = answer_status({**state, **context})

    assert result["reply"] == (
        "Calendar: no events in the next 14 days.\n"
        "Project status: no data yet. Step 3 will provision Milestones and Project Digest."
    )


def test_status_graph_reads_bounded_live_sources_and_keeps_the_turn():
    calendar = EmptyCalendar()
    notion = ReachableNotion()
    graph = build_status_graph(InMemorySaver(), calendar=calendar, notion=notion)
    config = {"configurable": {"thread_id": "status-test"}}

    first = graph.invoke({"message": "/status"}, config)
    second = graph.invoke({"message": "/status"}, config)

    assert first["turn"] == 1
    assert second["turn"] == 2
    assert calendar.calls[0]["singleEvents"] is True
    assert calendar.calls[0]["orderBy"] == "startTime"
    assert calendar.calls[0]["maxResults"] == 50
    assert notion.calls
