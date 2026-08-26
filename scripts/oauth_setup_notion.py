"""One-time operator OAuth consent flow for the official Notion MCP server.

Run this yourself, locally, in a machine with a real browser:

    python3 scripts/oauth_setup_notion.py

Unlike the Calendar flow, there is no pre-created OAuth client for Notion:
this script follows the MCP Authorization spec's discovery + Dynamic
Client Registration (RFC 7591) flow against mcp.notion.com directly, so no
manual app registration in a Notion developer portal is needed. See
DECISIONS.md, 25/08/26, "MCP transport" entry, and the follow-up research
in that same conversation confirming localhost redirect URIs and DCR are
both spec-mandated (modelcontextprotocol.io/specification, Authorization
section).

This is the first live run of this exact flow against Notion's real
server — if Notion's implementation deviates from the spec (e.g. no DCR
support), this script will fail with a clear error at that step rather
than silently doing the wrong thing. If it fails at the discovery or
registration step, that's useful signal to bring back, not a bug to
silently work around.

When authorizing in the browser, Notion will ask which pages/databases to
share with the connection — grant it only the Mission Control > MCV6 >
TUCSON subtree, per the Notion scoping hard rule in AGENTS.md. The
allowlist enforcement at the tool-adapter layer (Step 2) is defense in
depth on top of this, not a substitute for it.
"""

from __future__ import annotations

import json
import re
import sys
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from _oauth_common import open_browser, pkce_pair, run_local_callback_server  # noqa: E402

MCP_SERVER_URL = "https://mcp.notion.com/mcp"
REDIRECT_PORT = 8766
REDIRECT_URI = f"http://localhost:{REDIRECT_PORT}/callback"

# Notion's edge blocks the literal default urllib User-Agent ("Python-urllib/3.x")
# with a 403 before any application/OAuth logic runs — confirmed via curl
# (same request 403s with that UA string, 200s with any browser-like or even
# curl's own UA). Every outbound request needs a normal-looking UA.
COMMON_HEADERS = {
    "User-Agent": "Mozilla/5.0 (compatible; TUCSON-OAuth-Setup/1.0)",
    "Accept": "application/json",
}


def _get_json(url: str) -> dict:
    req = urllib.request.Request(url, headers=COMMON_HEADERS)
    with urllib.request.urlopen(req) as resp:
        return json.loads(resp.read())


def _post_json(url: str, body: dict, headers: dict | None = None) -> dict:
    data = json.dumps(body).encode()
    req = urllib.request.Request(url, data=data, method="POST", headers=COMMON_HEADERS)
    req.add_header("Content-Type", "application/json")
    for k, v in (headers or {}).items():
        req.add_header(k, v)
    with urllib.request.urlopen(req) as resp:
        return json.loads(resp.read())


def discover_protected_resource_metadata_url() -> str:
    """Per spec: an unauthenticated MCP request should 401 with a
    WWW-Authenticate header pointing at the resource metadata URL. Falls
    back to the conventional well-known path at the server's origin if
    the probe doesn't behave as the spec describes."""
    req = urllib.request.Request(
        MCP_SERVER_URL,
        data=json.dumps({"jsonrpc": "2.0", "id": 0, "method": "ping"}).encode(),
        method="POST",
        headers=COMMON_HEADERS,
    )
    req.add_header("Content-Type", "application/json")
    req.add_header("Accept", "application/json, text/event-stream")
    try:
        urllib.request.urlopen(req)
        print("WARNING: unauthenticated MCP request did not 401 as expected; continuing with well-known fallback.")
    except urllib.error.HTTPError as e:
        if e.code == 401:
            www_auth = e.headers.get("WWW-Authenticate", "")
            m = re.search(r'resource_metadata="([^"]+)"', www_auth)
            if m:
                return m.group(1)
        else:
            print(f"WARNING: unexpected status {e.code} probing MCP server; continuing with well-known fallback.")

    origin = urllib.parse.urlsplit(MCP_SERVER_URL)
    return f"{origin.scheme}://{origin.netloc}/.well-known/oauth-protected-resource"


def main() -> None:
    print(f"Discovering protected resource metadata for {MCP_SERVER_URL} ...")
    prm_url = discover_protected_resource_metadata_url()
    print(f"  -> {prm_url}")
    prm = _get_json(prm_url)

    auth_servers = prm.get("authorization_servers") or []
    if not auth_servers:
        sys.exit(f"Protected resource metadata has no authorization_servers: {prm}")
    auth_server = auth_servers[0]
    print(f"Authorization server: {auth_server}")

    # Use the canonical resource identifier the server itself declares, not our
    # guessed MCP_SERVER_URL (Notion's metadata declares "https://mcp.notion.com",
    # without the /mcp path, as the resource).
    resource = prm.get("resource", MCP_SERVER_URL)

    as_metadata_url = f"{auth_server.rstrip('/')}/.well-known/oauth-authorization-server"
    as_metadata = _get_json(as_metadata_url)

    authorization_endpoint = as_metadata["authorization_endpoint"]
    token_endpoint = as_metadata["token_endpoint"]
    registration_endpoint = as_metadata.get("registration_endpoint")

    if not registration_endpoint:
        sys.exit(
            "Authorization server does not advertise a registration_endpoint (no Dynamic "
            "Client Registration). A client_id must be obtained manually — stopping here "
            "rather than guessing. Metadata was:\n" + json.dumps(as_metadata, indent=2)
        )

    print(f"Registering a client via {registration_endpoint} ...")
    reg = _post_json(
        registration_endpoint,
        {
            "client_name": "TUCSON",
            "redirect_uris": [REDIRECT_URI],
            "grant_types": ["authorization_code", "refresh_token"],
            "response_types": ["code"],
            "token_endpoint_auth_method": "none",
        },
    )
    client_id = reg["client_id"]
    client_secret = reg.get("client_secret")
    auth_method = reg.get("token_endpoint_auth_method", "none")
    print(f"  -> client_id={client_id} auth_method={auth_method}")

    verifier, challenge = pkce_pair()
    state = verifier[:16]
    resource = MCP_SERVER_URL

    params = {
        "client_id": client_id,
        "redirect_uri": REDIRECT_URI,
        "response_type": "code",
        "state": state,
        "code_challenge": challenge,
        "code_challenge_method": "S256",
        "resource": resource,
    }
    scopes_supported = as_metadata.get("scopes_supported")
    if scopes_supported:
        params["scope"] = " ".join(scopes_supported)

    auth_url = f"{authorization_endpoint}?{urllib.parse.urlencode(params)}"
    open_browser(auth_url)

    print(f"Waiting for callback on http://localhost:{REDIRECT_PORT} ...")
    result = run_local_callback_server(REDIRECT_PORT)

    if "error" in result:
        sys.exit(f"Authorization failed: {result.get('error_description', result['error'])}")
    if result.get("state") != state:
        sys.exit("State mismatch — possible CSRF, aborting.")

    code = result["code"]

    token_body = {
        "grant_type": "authorization_code",
        "code": code,
        "redirect_uri": REDIRECT_URI,
        "client_id": client_id,
        "code_verifier": verifier,
        "resource": resource,
    }
    if client_secret and auth_method == "client_secret_post":
        token_body["client_secret"] = client_secret

    encoded = urllib.parse.urlencode(token_body).encode()
    req = urllib.request.Request(token_endpoint, data=encoded, method="POST", headers=COMMON_HEADERS)
    req.add_header("Content-Type", "application/x-www-form-urlencoded")
    if client_secret and auth_method == "client_secret_basic":
        import base64

        basic = base64.b64encode(f"{client_id}:{client_secret}".encode()).decode()
        req.add_header("Authorization", f"Basic {basic}")

    with urllib.request.urlopen(req) as resp:
        tokens = json.loads(resp.read())

    print("\n--- Token response ---")
    print(json.dumps(tokens, indent=2))
    print("\n--- Client registration (needed to refresh tokens later) ---")
    print(json.dumps(reg, indent=2))
    print("\nStore these in Secret Manager, then discard them from your terminal history, e.g.:")
    print(
        "  echo -n '<refresh_token or access_token>' | gcloud secrets create "
        "tucson-notion-mcp-refresh-token --data-file=- --project=project-tucson "
        "--replication-policy=automatic"
    )
    print(
        "  echo -n '<client_id>' | gcloud secrets create tucson-notion-mcp-client-id "
        "--data-file=- --project=project-tucson --replication-policy=automatic"
    )
    if client_secret:
        print(
            "  echo -n '<client_secret>' | gcloud secrets create tucson-notion-mcp-client-secret "
            "--data-file=- --project=project-tucson --replication-policy=automatic"
        )


if __name__ == "__main__":
    main()
