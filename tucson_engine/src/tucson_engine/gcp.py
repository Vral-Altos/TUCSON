"""Shared GCP client helpers.

Works around a bug observed with google-cloud-firestore 2.29.0 +
google-api-core 2.35.0: `Client._database_string` builds the database
resource name via `google.api_core.path_template.expand`, which
percent-encodes it as if for a REST URL path (`(default)` ->
`%28default%29`). The gRPC transport (the client's default) sends that
string as a literal protobuf field value with no URL-decoding step, so the
server rejects every request: `InvalidArgument: Invalid database id
%28default%29`. Confirmed via a direct REST call that the server wants the
raw, unescaped `(default)` string — REST accepted it verbatim. Fix:
pre-seed the client's cached `_database_string_internal` so the buggy
property getter is never invoked. If this is fixed upstream, this becomes a
no-op (harmless to leave in) rather than something that needs removing.
"""

from __future__ import annotations

from google.cloud import firestore


def _patch_database_string(client, project: str, database: str):
    client._database_string_internal = f"projects/{project}/databases/{database}"
    return client


def firestore_client(
    project: str, database: str = "(default)", *, credentials=None
) -> firestore.Client:
    client = firestore.Client(project=project, credentials=credentials)
    return _patch_database_string(client, project, database)


def firestore_async_client(
    project: str, database: str = "(default)", *, credentials=None
) -> firestore.AsyncClient:
    client = firestore.AsyncClient(project=project, credentials=credentials)
    return _patch_database_string(client, project, database)
