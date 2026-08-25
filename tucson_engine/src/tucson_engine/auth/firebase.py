"""Firebase Auth verification + single-operator allowlist.

Firebase Auth alone doesn't restrict who can sign up — it authenticates
anyone who registers. TUCSON is single-user, so every request must also
pass an explicit allowlist check against Firestore `allowed_operators/{uid}`
(_dev/ARCHITECTURE.md §5). Firebase Admin SDK picks up Application Default
Credentials automatically on Cloud Run — no key file needed in this project.
"""

from __future__ import annotations

import firebase_admin
from fastapi import Header, HTTPException
from firebase_admin import auth as firebase_auth

from tucson_engine.config import settings
from tucson_engine.gcp import firestore_client

_app: firebase_admin.App | None = None


def _get_app() -> firebase_admin.App:
    global _app
    if _app is None:
        _app = firebase_admin.initialize_app(options={"projectId": settings.gcp_project})
    return _app


def _is_allowlisted(uid: str) -> bool:
    db = firestore_client(settings.gcp_project, settings.firestore_database)
    doc = db.collection("allowed_operators").document(uid).get()
    return doc.exists


async def require_operator(authorization: str | None = Header(default=None)) -> str:
    """FastAPI dependency: verifies the bearer ID token, returns the operator's uid.

    Raises 401 for a missing/invalid token, 403 for a valid token that isn't
    the allowlisted operator — anyone else who signs up must never reach a
    route protected by this dependency.
    """
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="Missing bearer token")
    token = authorization.removeprefix("Bearer ").strip()

    try:
        decoded = firebase_auth.verify_id_token(token, app=_get_app())
    except Exception as exc:  # noqa: BLE001 — surface as a clean 401, log the real cause
        raise HTTPException(status_code=401, detail=f"Invalid token: {exc}") from exc

    uid = decoded["uid"]
    if not _is_allowlisted(uid):
        raise HTTPException(status_code=403, detail="Not the TUCSON operator")
    return uid
