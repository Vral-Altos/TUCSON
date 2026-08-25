"""/health must work with zero GCP credentials configured — see main.py's
lazy graph construction. This is what makes it a safe Cloud Run liveness
probe target and a safe local/CI smoke test.
"""

from fastapi.testclient import TestClient

from tucson_engine.main import app


def test_health_ok():
    client = TestClient(app)
    resp = client.get("/health")
    assert resp.status_code == 200
    body = resp.json()
    assert body["status"] == "ok"
    assert body["project"] == "project-tucson"


def test_chat_requires_auth():
    client = TestClient(app)
    resp = client.post("/chat", json={"thread_id": "t1", "message": "hi"})
    assert resp.status_code == 401
