"""Conformance test for FirestoreSaver against real Firestore on project-tucson.

Runs against live infra deliberately (per the "test against real
infrastructure semantics, not fixture replicas" lesson carried over from
prior work — a mocked Firestore client would happily pass while missing
real quirks like Firestore's reserved `__.*__` document-ID pattern). Uses a
uniquely-prefixed thread_id and deletes everything it wrote in a fixture
teardown, so repeated runs don't accumulate junk in the project.
"""

from __future__ import annotations

import time
import uuid

import pytest
from google.cloud import firestore

from tucson_engine.checkpointer.firestore_checkpointer import FirestoreSaver


@pytest.fixture
def saver(firestore_client: firestore.Client, firestore_async_client: firestore.AsyncClient):
    return FirestoreSaver(firestore_client, firestore_async_client)


@pytest.fixture
def thread_id():
    tid = f"test-{uuid.uuid4()}"
    yield tid


def _checkpoint(cp_id: str, values: dict, versions: dict) -> dict:
    return {
        "v": 1,
        "id": cp_id,
        "ts": "2026-08-25T00:00:00+00:00",
        "channel_values": values,
        "channel_versions": versions,
        "versions_seen": {},
        "updated_channels": None,
    }


def test_put_and_get_tuple_roundtrip(saver: FirestoreSaver, thread_id: str):
    config = {"configurable": {"thread_id": thread_id, "checkpoint_ns": ""}}
    cp = _checkpoint("cp-1", {"message": "hello"}, {"message": 1})

    result_config = saver.put(config, cp, {"source": "input", "step": -1}, {"message": 1})
    assert result_config["configurable"]["checkpoint_id"] == "cp-1"

    tup = saver.get_tuple(result_config)
    assert tup is not None
    assert tup.checkpoint["channel_values"] == {"message": "hello"}
    assert tup.metadata["source"] == "input"


def test_put_writes_then_read_pending(saver: FirestoreSaver, thread_id: str):
    config = {"configurable": {"thread_id": thread_id, "checkpoint_ns": ""}}
    cp = _checkpoint("cp-1", {}, {})
    result_config = saver.put(config, cp, {"source": "loop", "step": 0}, {})

    saver.put_writes(result_config, [("reply", "hi there")], task_id="task-1")

    tup = saver.get_tuple(result_config)
    assert tup is not None
    assert tup.pending_writes == [("task-1", "reply", "hi there")]


def test_list_orders_newest_first(saver: FirestoreSaver, thread_id: str):
    config = {"configurable": {"thread_id": thread_id, "checkpoint_ns": ""}}
    for i in range(3):
        cp = _checkpoint(f"cp-{i}", {"n": i}, {"n": i + 1})
        saver.put(config, cp, {"source": "loop", "step": i}, {"n": i + 1})

    tuples = list(saver.list(config))
    ids = [t.config["configurable"]["checkpoint_id"] for t in tuples]
    assert ids == ["cp-2", "cp-1", "cp-0"]


def test_get_tuple_missing_thread_returns_none(saver: FirestoreSaver):
    config = {"configurable": {"thread_id": f"nonexistent-{uuid.uuid4()}", "checkpoint_ns": ""}}
    assert saver.get_tuple(config) is None


@pytest.mark.asyncio
async def test_async_roundtrip(saver: FirestoreSaver, thread_id: str):
    config = {"configurable": {"thread_id": thread_id, "checkpoint_ns": ""}}
    cp = _checkpoint("cp-1", {"message": "async hello"}, {"message": 1})

    result_config = await saver.aput(config, cp, {"source": "input", "step": -1}, {"message": 1})
    tup = await saver.aget_tuple(result_config)
    assert tup is not None
    assert tup.checkpoint["channel_values"] == {"message": "async hello"}


def test_delete_thread_removes_everything(saver: FirestoreSaver, thread_id: str):
    config = {"configurable": {"thread_id": thread_id, "checkpoint_ns": ""}}
    cp = _checkpoint("cp-1", {"message": "to be deleted"}, {"message": 1})
    saver.put(config, cp, {"source": "input", "step": -1}, {"message": 1})

    saver.delete_thread(thread_id)

    assert saver.get_tuple(config) is None


@pytest.fixture(autouse=True)
def _cleanup(saver: FirestoreSaver, thread_id: str):
    yield
    saver.delete_thread(thread_id)
