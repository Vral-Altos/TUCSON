"""Shared helpers for the one-time operator OAuth setup scripts.

These scripts are run manually by the operator on their own machine (they
need a real browser) — they are not called by tucson_engine at runtime.
Stdlib-only, deliberately: this is throwaway setup tooling, not worth a
project dependency.
"""

from __future__ import annotations

import base64
import hashlib
import http.server
import secrets
import subprocess
import threading
import urllib.parse
import webbrowser


def pkce_pair() -> tuple[str, str]:
    verifier = base64.urlsafe_b64encode(secrets.token_bytes(40)).rstrip(b"=").decode()
    challenge = (
        base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest())
        .rstrip(b"=")
        .decode()
    )
    return verifier, challenge


class _CallbackHandler(http.server.BaseHTTPRequestHandler):
    result: dict = {}
    done: threading.Event = threading.Event()

    def do_GET(self):  # noqa: N802 (stdlib method name)
        parsed = urllib.parse.urlparse(self.path)
        params = urllib.parse.parse_qs(parsed.query)
        _CallbackHandler.result = {k: v[0] for k, v in params.items()}
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        if "error" in params:
            body = f"<html><body><h2>Authorization failed: {params['error'][0]}</h2>You can close this tab.</body></html>"
        else:
            body = "<html><body><h2>Authorized.</h2>You can close this tab and return to the terminal.</body></html>"
        self.wfile.write(body.encode())
        _CallbackHandler.done.set()

    def log_message(self, *args):  # silence default stderr logging
        pass


def run_local_callback_server(port: int, timeout_seconds: int = 300) -> dict[str, str]:
    """Starts a one-shot local HTTP server, opens no browser itself (caller
    does that after the server is listening), blocks until exactly one
    callback request lands or timeout_seconds elapses, then returns the
    query params of that request (e.g. {"code": ..., "state": ...} or
    {"error": ...})."""
    _CallbackHandler.result = {}
    _CallbackHandler.done = threading.Event()
    server = http.server.HTTPServer(("localhost", port), _CallbackHandler)
    thread = threading.Thread(target=server.handle_request, daemon=True)
    thread.start()
    if not _CallbackHandler.done.wait(timeout=timeout_seconds):
        server.server_close()
        raise TimeoutError(
            f"No callback received on http://localhost:{port} within {timeout_seconds}s"
        )
    server.server_close()
    return _CallbackHandler.result


def open_browser(url: str) -> None:
    print("\nOpening your browser for authorization. If it doesn't open, visit:\n")
    print(url)
    print()
    webbrowser.open(url)


def store_secret_version(project_id: str, secret_name: str, value: str) -> str:
    """Pass credential material to Secret Manager only through subprocess stdin."""
    result = subprocess.run(
        [
            "gcloud",
            "secrets",
            "versions",
            "add",
            secret_name,
            "--data-file=-",
            f"--project={project_id}",
        ],
        input=value,
        text=True,
        capture_output=True,
        check=False,
    )
    if result.returncode:
        detail = result.stderr.strip() or result.stdout.strip() or "unknown gcloud failure"
        raise RuntimeError(f"Could not store {secret_name}: {detail}")
    return result.stdout.strip()
