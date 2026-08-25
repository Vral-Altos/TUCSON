from fastapi import Depends, FastAPI
from pydantic import BaseModel

from tucson_engine.auth import require_operator
from tucson_engine.checkpointer import FirestoreSaver
from tucson_engine.config import settings
from tucson_engine.graph import build_hello_graph

app = FastAPI(title="tucson-engine")

# Lazily constructed: /health must work without touching Firestore/credentials
# at all (fast, dependency-free liveness probe — Cloud Run startup shouldn't
# fail just because Firestore has a transient hiccup, and local dev/tests
# that only need /health shouldn't require GCP credentials to be configured).
_graph = None


def _get_graph():
    global _graph
    if _graph is None:
        saver = FirestoreSaver.from_project(settings.gcp_project, settings.firestore_database)
        _graph = build_hello_graph(saver)
    return _graph


class ChatRequest(BaseModel):
    thread_id: str
    message: str


class ChatResponse(BaseModel):
    reply: str
    turn: int


@app.get("/health")
async def health() -> dict:
    """Unauthenticated — Cloud Run startup/liveness probe target."""
    return {"status": "ok", "project": settings.gcp_project}


@app.post("/chat", response_model=ChatResponse)
async def chat(req: ChatRequest, uid: str = Depends(require_operator)) -> ChatResponse:
    """Step 1 skeleton endpoint — proves the full deploy loop, not real chat.

    Replaced by the real scope-escalation graph entrypoint in later steps.
    """
    config = {"configurable": {"thread_id": req.thread_id}}
    result = await _get_graph().ainvoke({"message": req.message}, config)
    return ChatResponse(reply=result["reply"], turn=result["turn"])
