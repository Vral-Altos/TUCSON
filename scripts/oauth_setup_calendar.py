"""One-time operator OAuth consent flow for Google Calendar MCP.

Run this yourself, locally, in a machine with a real browser:

    python3 scripts/oauth_setup_calendar.py

It reads the OAuth web-client JSON from creds/gcp_webclient_1.json (never
committed — see .gitignore), walks you through the consent screen, and
stores the resulting refresh token directly in Secret Manager. The redirect URI below MUST be added
to the OAuth client in Cloud Console first (APIs & Services > Credentials
> this client > Authorized redirect URIs) or Google will reject the
request with redirect_uri_mismatch.

Scopes used are the minimum Google-documented set for Calendar MCP read +
write access as of 18/08/26:

- `https://www.googleapis.com/auth/calendar.readonly`
- `https://www.googleapis.com/auth/calendar.events`
- `https://www.googleapis.com/auth/calendar.calendars`

The earlier single-scope `calendar.events` setup proved insufficient live on
26/08/26: `list_calendars` returned `403 Request had insufficient
authentication scopes.` against `https://calendarmcp.googleapis.com/mcp/v1`.
These three scopes match Google's published requirements for read-only
actions plus event creation and calendar metadata updates.

The token response is never printed or written locally. The script passes the
refresh token to Secret Manager only through `gcloud` subprocess stdin.
"""

from __future__ import annotations

import json
import sys
import urllib.parse
import urllib.request
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
from _oauth_common import (  # noqa: E402
    open_browser,
    pkce_pair,
    run_local_callback_server,
    store_secret_version,
)

CREDS_PATH = Path(__file__).parent.parent / "creds" / "gcp_webclient_1.json"
REDIRECT_PORT = 8765
REDIRECT_URI = f"http://localhost:{REDIRECT_PORT}/oauth/callback"
GCP_PROJECT = "project-tucson"
GOOGLE_CALENDAR_REFRESH_TOKEN_SECRET = "gcp_refresh_token_1"
SCOPES = [
    "https://www.googleapis.com/auth/calendar.readonly",
    "https://www.googleapis.com/auth/calendar.events",
    "https://www.googleapis.com/auth/calendar.calendars",
]


def main() -> None:
    if not CREDS_PATH.exists():
        sys.exit(f"Missing {CREDS_PATH} — save the Google Cloud OAuth web-client JSON there first.")

    web = json.loads(CREDS_PATH.read_text())["web"]
    client_id = web["client_id"]
    client_secret = web["client_secret"]
    auth_uri = web["auth_uri"]
    token_uri = web["token_uri"]

    verifier, challenge = pkce_pair()
    state = verifier[:16]

    params = {
        "client_id": client_id,
        "redirect_uri": REDIRECT_URI,
        "response_type": "code",
        "scope": " ".join(SCOPES),
        "access_type": "offline",
        "prompt": "consent",  # forces a refresh_token even on repeat runs
        "state": state,
        "code_challenge": challenge,
        "code_challenge_method": "S256",
    }
    auth_url = f"{auth_uri}?{urllib.parse.urlencode(params)}"
    open_browser(auth_url)

    print(f"Waiting for callback on http://localhost:{REDIRECT_PORT} ...")
    result = run_local_callback_server(REDIRECT_PORT)

    if "error" in result:
        sys.exit(f"Authorization failed: {result['error']}")
    if result.get("state") != state:
        sys.exit("State mismatch — possible CSRF, aborting.")

    code = result["code"]

    token_req = urllib.parse.urlencode(
        {
            "code": code,
            "client_id": client_id,
            "client_secret": client_secret,
            "redirect_uri": REDIRECT_URI,
            "grant_type": "authorization_code",
            "code_verifier": verifier,
        }
    ).encode()

    req = urllib.request.Request(token_uri, data=token_req, method="POST")
    req.add_header("Content-Type", "application/x-www-form-urlencoded")
    with urllib.request.urlopen(req) as resp:
        tokens = json.loads(resp.read())

    refresh_token = tokens.get("refresh_token")
    if not refresh_token:
        sys.exit("Token response did not contain a refresh_token; no Secret Manager changes made.")

    try:
        result = store_secret_version(
            GCP_PROJECT,
            GOOGLE_CALENDAR_REFRESH_TOKEN_SECRET,
            refresh_token,
        )
    except RuntimeError as exc:
        sys.exit(str(exc))

    print("\nOAuth consent completed. New Secret Manager version stored:")
    print(f"  {GOOGLE_CALENDAR_REFRESH_TOKEN_SECRET}: {result}")
    print("Token material was not printed; discard this terminal session normally.")


if __name__ == "__main__":
    main()
