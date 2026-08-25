"""Local test fixtures.

Local ADC (`gcloud auth application-default login`) isn't set up for the
`project-tucson` account in this environment — the interactive OAuth flow it
needs can't complete in a non-browser session. Cloud Run doesn't have this
problem (it gets credentials from the metadata server automatically), so
this bridge is local-dev-only: it builds Firestore credentials directly from
`gcloud auth print-access-token` under the active `gcloud` CLI account
instead of going through ADC.
"""

from __future__ import annotations

import subprocess

import google.auth.credentials
import pytest
from google.cloud import firestore

from tucson_engine.gcp import firestore_async_client as firestore_async_client_helper
from tucson_engine.gcp import firestore_client as firestore_client_helper


class _StaticTokenCredentials(google.auth.credentials.Credentials):
    def __init__(self, token: str) -> None:
        super().__init__()
        self.token = token

    def refresh(self, request) -> None:  # pragma: no cover - token is short-lived, tests are fast
        pass


def _gcloud_access_token() -> str:
    out = subprocess.run(
        ["gcloud", "auth", "print-access-token"],
        capture_output=True,
        text=True,
        check=True,
    )
    return out.stdout.strip()


@pytest.fixture(scope="session")
def gcp_project() -> str:
    return "project-tucson"


@pytest.fixture(scope="session")
def firestore_client(gcp_project: str) -> firestore.Client:
    creds = _StaticTokenCredentials(_gcloud_access_token())
    return firestore_client_helper(gcp_project, credentials=creds)


@pytest.fixture(scope="session")
def firestore_async_client(gcp_project: str) -> firestore.AsyncClient:
    creds = _StaticTokenCredentials(_gcloud_access_token())
    return firestore_async_client_helper(gcp_project, credentials=creds)
