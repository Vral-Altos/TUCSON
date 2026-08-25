"""Custom Firestore-backed LangGraph checkpointer.

LangGraph's first-party checkpointers (Postgres, SQLite, Redis) all assume an
always-on database, which violates TUCSON's cheap-first / scale-to-zero rule
(AGENTS.md §2). This implements the same on-disk shape InMemorySaver uses
(checkpoint blobs + per-channel value blobs + pending writes), persisted to
Firestore instead of process memory, so state survives Cloud Run scaling to
zero between turns.

Firestore layout, all under a single `checkpoints` root collection:

    checkpoints/{thread_id}/namespaces/{ns_id}/entries/{checkpoint_id}
        fields: checkpoint_type, checkpoint_blob, metadata_type, metadata_blob,
                parent_checkpoint_id, channel_versions (map), created_at

    checkpoints/{thread_id}/namespaces/{ns_id}/blobs/{channel}__{version}
        fields: value_type, value_blob

    checkpoints/{thread_id}/namespaces/{ns_id}/writes/{checkpoint_id}__{task_id}__{idx}
        fields: task_id, channel, value_type, value_blob, task_path, idx,
                checkpoint_id (kept as a field too, for the `list` filter)

`ns_id` is `checkpoint_ns` with the empty string mapped to "default" — Firestore
document IDs can't be empty, and IDs matching `__.*__` are reserved, so a bare
"__root__" placeholder isn't usable either.

Both sync and async methods hit Firestore directly (via `firestore.Client` and
`firestore.AsyncClient` respectively) rather than one wrapping the other with
a thread pool — this mirrors how langgraph-checkpoint-postgres keeps separate
sync/async connections, and keeps the async path genuinely non-blocking for
the FastAPI service.
"""

from __future__ import annotations

from collections.abc import AsyncIterator, Iterator, Sequence
from datetime import datetime, timezone
from typing import Any

from google.cloud import firestore
from google.cloud.firestore_v1.base_query import FieldFilter

from langgraph.checkpoint.base import (
    WRITES_IDX_MAP,
    BaseCheckpointSaver,
    ChannelVersions,
    Checkpoint,
    CheckpointMetadata,
    CheckpointTuple,
    SerializerProtocol,
    get_checkpoint_id,
    get_checkpoint_metadata,
)

_DEFAULT_NS = "default"


def _ns_id(checkpoint_ns: str) -> str:
    return checkpoint_ns or _DEFAULT_NS


def _blob_doc_id(channel: str, version: Any) -> str:
    return f"{channel}__{version}"


def _write_doc_id(checkpoint_id: str, task_id: str, idx: int) -> str:
    return f"{checkpoint_id}__{task_id}__{idx}"


class FirestoreSaver(BaseCheckpointSaver[str]):
    """LangGraph `BaseCheckpointSaver` backed by Firestore.

    Args:
        client: sync `google.cloud.firestore.Client`, used by the sync methods.
        async_client: `google.cloud.firestore.AsyncClient`, used by the async
            methods. Construct both against the same project/database.
        serde: optional custom serializer; defaults to LangGraph's JsonPlus.
    """

    def __init__(
        self,
        client: firestore.Client,
        async_client: firestore.AsyncClient,
        *,
        serde: SerializerProtocol | None = None,
    ) -> None:
        super().__init__(serde=serde)
        self._db = client
        self._adb = async_client

    @classmethod
    def from_project(cls, project: str, database: str = "(default)") -> "FirestoreSaver":
        from tucson_engine.gcp import firestore_async_client, firestore_client

        return cls(
            firestore_client(project, database),
            firestore_async_client(project, database),
        )

    # -- path helpers ---------------------------------------------------

    def _ns_ref(self, db: firestore.Client, thread_id: str, checkpoint_ns: str):
        return (
            db.collection("checkpoints")
            .document(thread_id)
            .collection("namespaces")
            .document(_ns_id(checkpoint_ns))
        )

    # -- sync -------------------------------------------------------------

    def get_tuple(self, config: dict) -> CheckpointTuple | None:
        thread_id = config["configurable"]["thread_id"]
        checkpoint_ns = config["configurable"].get("checkpoint_ns", "")
        ns_ref = self._ns_ref(self._db, thread_id, checkpoint_ns)

        checkpoint_id = get_checkpoint_id(config)
        if checkpoint_id:
            snap = ns_ref.collection("entries").document(checkpoint_id).get()
            if not snap.exists:
                return None
            entry = snap.to_dict()
        else:
            docs = list(
                ns_ref.collection("entries")
                .order_by("checkpoint_id", direction=firestore.Query.DESCENDING)
                .limit(1)
                .stream()
            )
            if not docs:
                return None
            checkpoint_id = docs[0].id
            entry = docs[0].to_dict()

        checkpoint = self.serde.loads_typed((entry["checkpoint_type"], entry["checkpoint_blob"]))
        channel_values = self._load_blobs_sync(ns_ref, checkpoint["channel_versions"])
        writes = self._load_writes_sync(ns_ref, checkpoint_id)
        metadata = self.serde.loads_typed((entry["metadata_type"], entry["metadata_blob"]))
        parent_id = entry.get("parent_checkpoint_id")

        return CheckpointTuple(
            config={
                "configurable": {
                    "thread_id": thread_id,
                    "checkpoint_ns": checkpoint_ns,
                    "checkpoint_id": checkpoint_id,
                }
            },
            checkpoint={**checkpoint, "channel_values": channel_values},
            metadata=metadata,
            pending_writes=writes,
            parent_config=(
                {
                    "configurable": {
                        "thread_id": thread_id,
                        "checkpoint_ns": checkpoint_ns,
                        "checkpoint_id": parent_id,
                    }
                }
                if parent_id
                else None
            ),
        )

    def list(
        self,
        config: dict | None,
        *,
        filter: dict[str, Any] | None = None,
        before: dict | None = None,
        limit: int | None = None,
    ) -> Iterator[CheckpointTuple]:
        if config is None:
            raise NotImplementedError(
                "FirestoreSaver.list requires a config with thread_id; "
                "cross-thread listing is not supported in v1."
            )
        thread_id = config["configurable"]["thread_id"]
        checkpoint_ns = config["configurable"].get("checkpoint_ns", "")
        ns_ref = self._ns_ref(self._db, thread_id, checkpoint_ns)

        query = ns_ref.collection("entries").order_by(
            "checkpoint_id", direction=firestore.Query.DESCENDING
        )
        before_id = get_checkpoint_id(before) if before else None
        count = 0
        for doc in query.stream():
            if before_id and doc.id >= before_id:
                continue
            entry = doc.to_dict()
            metadata = self.serde.loads_typed((entry["metadata_type"], entry["metadata_blob"]))
            if filter and not all(v == metadata.get(k) for k, v in filter.items()):
                continue
            if limit is not None and count >= limit:
                break
            count += 1

            checkpoint = self.serde.loads_typed(
                (entry["checkpoint_type"], entry["checkpoint_blob"])
            )
            channel_values = self._load_blobs_sync(ns_ref, checkpoint["channel_versions"])
            writes = self._load_writes_sync(ns_ref, doc.id)
            parent_id = entry.get("parent_checkpoint_id")

            yield CheckpointTuple(
                config={
                    "configurable": {
                        "thread_id": thread_id,
                        "checkpoint_ns": checkpoint_ns,
                        "checkpoint_id": doc.id,
                    }
                },
                checkpoint={**checkpoint, "channel_values": channel_values},
                metadata=metadata,
                pending_writes=writes,
                parent_config=(
                    {
                        "configurable": {
                            "thread_id": thread_id,
                            "checkpoint_ns": checkpoint_ns,
                            "checkpoint_id": parent_id,
                        }
                    }
                    if parent_id
                    else None
                ),
            )

    def put(
        self,
        config: dict,
        checkpoint: Checkpoint,
        metadata: CheckpointMetadata,
        new_versions: ChannelVersions,
    ) -> dict:
        thread_id = config["configurable"]["thread_id"]
        checkpoint_ns = config["configurable"]["checkpoint_ns"]
        ns_ref = self._ns_ref(self._db, thread_id, checkpoint_ns)

        c = dict(checkpoint)
        values: dict[str, Any] = c.pop("channel_values")
        batch = self._db.batch()
        # Without this, ns_ref is a "phantom" document (has subcollections but
        # was never itself set) and won't be listed by delete_thread's
        # `thread_ref.collection("namespaces").stream()` — a real Firestore
        # quirk that silently broke thread deletion until this fix.
        batch.set(
            ns_ref, {"thread_id": thread_id, "checkpoint_ns": checkpoint_ns}, merge=True
        )
        for k, v in new_versions.items():
            vtype, vblob = self.serde.dumps_typed(values[k]) if k in values else ("empty", b"")
            batch.set(
                ns_ref.collection("blobs").document(_blob_doc_id(k, v)),
                {"value_type": vtype, "value_blob": vblob},
            )

        ctype, cblob = self.serde.dumps_typed(c)
        mtype, mblob = self.serde.dumps_typed(get_checkpoint_metadata(config, metadata))
        batch.set(
            ns_ref.collection("entries").document(checkpoint["id"]),
            {
                "checkpoint_id": checkpoint["id"],
                "checkpoint_type": ctype,
                "checkpoint_blob": cblob,
                "metadata_type": mtype,
                "metadata_blob": mblob,
                "parent_checkpoint_id": config["configurable"].get("checkpoint_id"),
                "created_at": datetime.now(timezone.utc),
            },
        )
        batch.commit()

        return {
            "configurable": {
                "thread_id": thread_id,
                "checkpoint_ns": checkpoint_ns,
                "checkpoint_id": checkpoint["id"],
            }
        }

    def put_writes(
        self,
        config: dict,
        writes: Sequence[tuple[str, Any]],
        task_id: str,
        task_path: str = "",
    ) -> None:
        thread_id = config["configurable"]["thread_id"]
        checkpoint_ns = config["configurable"].get("checkpoint_ns", "")
        checkpoint_id = config["configurable"]["checkpoint_id"]
        ns_ref = self._ns_ref(self._db, thread_id, checkpoint_ns)

        batch = self._db.batch()
        for idx, (channel, value) in enumerate(writes):
            write_idx = WRITES_IDX_MAP.get(channel, idx)
            doc_ref = ns_ref.collection("writes").document(
                _write_doc_id(checkpoint_id, task_id, write_idx)
            )
            if write_idx >= 0 and doc_ref.get().exists:
                continue
            vtype, vblob = self.serde.dumps_typed(value)
            batch.set(
                doc_ref,
                {
                    "task_id": task_id,
                    "channel": channel,
                    "value_type": vtype,
                    "value_blob": vblob,
                    "task_path": task_path,
                    "idx": write_idx,
                    "checkpoint_id": checkpoint_id,
                },
            )
        batch.commit()

    def delete_thread(self, thread_id: str) -> None:
        thread_ref = self._db.collection("checkpoints").document(thread_id)
        for ns_doc in thread_ref.collection("namespaces").stream():
            ns_ref = ns_doc.reference
            for sub in ("entries", "blobs", "writes"):
                for doc in ns_ref.collection(sub).stream():
                    doc.reference.delete()
            ns_ref.delete()
        thread_ref.delete()

    def _load_blobs_sync(self, ns_ref, versions: dict[str, Any]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for channel, version in versions.items():
            snap = ns_ref.collection("blobs").document(_blob_doc_id(channel, version)).get()
            if not snap.exists:
                continue
            entry = snap.to_dict()
            if entry["value_type"] == "empty":
                continue
            result[channel] = self.serde.loads_typed((entry["value_type"], entry["value_blob"]))
        return result

    def _load_writes_sync(self, ns_ref, checkpoint_id: str) -> list[tuple[str, str, Any]]:
        docs = (
            ns_ref.collection("writes")
            .where(filter=FieldFilter("checkpoint_id", "==", checkpoint_id))
            .order_by("idx")
            .stream()
        )
        return [
            (
                d.to_dict()["task_id"],
                d.to_dict()["channel"],
                self.serde.loads_typed((d.to_dict()["value_type"], d.to_dict()["value_blob"])),
            )
            for d in docs
        ]

    # -- async --------------------------------------------------------------

    async def aget_tuple(self, config: dict) -> CheckpointTuple | None:
        thread_id = config["configurable"]["thread_id"]
        checkpoint_ns = config["configurable"].get("checkpoint_ns", "")
        ns_ref = self._ns_ref(self._adb, thread_id, checkpoint_ns)

        checkpoint_id = get_checkpoint_id(config)
        if checkpoint_id:
            snap = await ns_ref.collection("entries").document(checkpoint_id).get()
            if not snap.exists:
                return None
            entry = snap.to_dict()
        else:
            docs = [
                d
                async for d in ns_ref.collection("entries")
                .order_by("checkpoint_id", direction=firestore.Query.DESCENDING)
                .limit(1)
                .stream()
            ]
            if not docs:
                return None
            checkpoint_id = docs[0].id
            entry = docs[0].to_dict()

        checkpoint = self.serde.loads_typed((entry["checkpoint_type"], entry["checkpoint_blob"]))
        channel_values = await self._load_blobs_async(ns_ref, checkpoint["channel_versions"])
        writes = await self._load_writes_async(ns_ref, checkpoint_id)
        metadata = self.serde.loads_typed((entry["metadata_type"], entry["metadata_blob"]))
        parent_id = entry.get("parent_checkpoint_id")

        return CheckpointTuple(
            config={
                "configurable": {
                    "thread_id": thread_id,
                    "checkpoint_ns": checkpoint_ns,
                    "checkpoint_id": checkpoint_id,
                }
            },
            checkpoint={**checkpoint, "channel_values": channel_values},
            metadata=metadata,
            pending_writes=writes,
            parent_config=(
                {
                    "configurable": {
                        "thread_id": thread_id,
                        "checkpoint_ns": checkpoint_ns,
                        "checkpoint_id": parent_id,
                    }
                }
                if parent_id
                else None
            ),
        )

    async def alist(
        self,
        config: dict | None,
        *,
        filter: dict[str, Any] | None = None,
        before: dict | None = None,
        limit: int | None = None,
    ) -> AsyncIterator[CheckpointTuple]:
        if config is None:
            raise NotImplementedError(
                "FirestoreSaver.alist requires a config with thread_id; "
                "cross-thread listing is not supported in v1."
            )
        thread_id = config["configurable"]["thread_id"]
        checkpoint_ns = config["configurable"].get("checkpoint_ns", "")
        ns_ref = self._ns_ref(self._adb, thread_id, checkpoint_ns)

        query = ns_ref.collection("entries").order_by(
            "checkpoint_id", direction=firestore.Query.DESCENDING
        )
        before_id = get_checkpoint_id(before) if before else None
        count = 0
        async for doc in query.stream():
            if before_id and doc.id >= before_id:
                continue
            entry = doc.to_dict()
            metadata = self.serde.loads_typed((entry["metadata_type"], entry["metadata_blob"]))
            if filter and not all(v == metadata.get(k) for k, v in filter.items()):
                continue
            if limit is not None and count >= limit:
                break
            count += 1

            checkpoint = self.serde.loads_typed(
                (entry["checkpoint_type"], entry["checkpoint_blob"])
            )
            channel_values = await self._load_blobs_async(ns_ref, checkpoint["channel_versions"])
            writes = await self._load_writes_async(ns_ref, doc.id)
            parent_id = entry.get("parent_checkpoint_id")

            yield CheckpointTuple(
                config={
                    "configurable": {
                        "thread_id": thread_id,
                        "checkpoint_ns": checkpoint_ns,
                        "checkpoint_id": doc.id,
                    }
                },
                checkpoint={**checkpoint, "channel_values": channel_values},
                metadata=metadata,
                pending_writes=writes,
                parent_config=(
                    {
                        "configurable": {
                            "thread_id": thread_id,
                            "checkpoint_ns": checkpoint_ns,
                            "checkpoint_id": parent_id,
                        }
                    }
                    if parent_id
                    else None
                ),
            )

    async def aput(
        self,
        config: dict,
        checkpoint: Checkpoint,
        metadata: CheckpointMetadata,
        new_versions: ChannelVersions,
    ) -> dict:
        thread_id = config["configurable"]["thread_id"]
        checkpoint_ns = config["configurable"]["checkpoint_ns"]
        ns_ref = self._ns_ref(self._adb, thread_id, checkpoint_ns)

        c = dict(checkpoint)
        values: dict[str, Any] = c.pop("channel_values")
        batch = self._adb.batch()
        batch.set(
            ns_ref, {"thread_id": thread_id, "checkpoint_ns": checkpoint_ns}, merge=True
        )
        for k, v in new_versions.items():
            vtype, vblob = self.serde.dumps_typed(values[k]) if k in values else ("empty", b"")
            batch.set(
                ns_ref.collection("blobs").document(_blob_doc_id(k, v)),
                {"value_type": vtype, "value_blob": vblob},
            )

        ctype, cblob = self.serde.dumps_typed(c)
        mtype, mblob = self.serde.dumps_typed(get_checkpoint_metadata(config, metadata))
        batch.set(
            ns_ref.collection("entries").document(checkpoint["id"]),
            {
                "checkpoint_id": checkpoint["id"],
                "checkpoint_type": ctype,
                "checkpoint_blob": cblob,
                "metadata_type": mtype,
                "metadata_blob": mblob,
                "parent_checkpoint_id": config["configurable"].get("checkpoint_id"),
                "created_at": datetime.now(timezone.utc),
            },
        )
        await batch.commit()

        return {
            "configurable": {
                "thread_id": thread_id,
                "checkpoint_ns": checkpoint_ns,
                "checkpoint_id": checkpoint["id"],
            }
        }

    async def aput_writes(
        self,
        config: dict,
        writes: Sequence[tuple[str, Any]],
        task_id: str,
        task_path: str = "",
    ) -> None:
        thread_id = config["configurable"]["thread_id"]
        checkpoint_ns = config["configurable"].get("checkpoint_ns", "")
        checkpoint_id = config["configurable"]["checkpoint_id"]
        ns_ref = self._ns_ref(self._adb, thread_id, checkpoint_ns)

        batch = self._adb.batch()
        for idx, (channel, value) in enumerate(writes):
            write_idx = WRITES_IDX_MAP.get(channel, idx)
            doc_ref = ns_ref.collection("writes").document(
                _write_doc_id(checkpoint_id, task_id, write_idx)
            )
            if write_idx >= 0 and (await doc_ref.get()).exists:
                continue
            vtype, vblob = self.serde.dumps_typed(value)
            batch.set(
                doc_ref,
                {
                    "task_id": task_id,
                    "channel": channel,
                    "value_type": vtype,
                    "value_blob": vblob,
                    "task_path": task_path,
                    "idx": write_idx,
                    "checkpoint_id": checkpoint_id,
                },
            )
        await batch.commit()

    async def adelete_thread(self, thread_id: str) -> None:
        thread_ref = self._adb.collection("checkpoints").document(thread_id)
        async for ns_doc in thread_ref.collection("namespaces").stream():
            ns_ref = ns_doc.reference
            for sub in ("entries", "blobs", "writes"):
                async for doc in ns_ref.collection(sub).stream():
                    await doc.reference.delete()
            await ns_ref.delete()
        await thread_ref.delete()

    async def _load_blobs_async(self, ns_ref, versions: dict[str, Any]) -> dict[str, Any]:
        result: dict[str, Any] = {}
        for channel, version in versions.items():
            snap = await ns_ref.collection("blobs").document(_blob_doc_id(channel, version)).get()
            if not snap.exists:
                continue
            entry = snap.to_dict()
            if entry["value_type"] == "empty":
                continue
            result[channel] = self.serde.loads_typed((entry["value_type"], entry["value_blob"]))
        return result

    async def _load_writes_async(self, ns_ref, checkpoint_id: str) -> list[tuple[str, str, Any]]:
        docs = ns_ref.collection("writes").where(
            filter=FieldFilter("checkpoint_id", "==", checkpoint_id)
        ).order_by("idx")
        return [
            (
                d.to_dict()["task_id"],
                d.to_dict()["channel"],
                self.serde.loads_typed((d.to_dict()["value_type"], d.to_dict()["value_blob"])),
            )
            async for d in docs.stream()
        ]
