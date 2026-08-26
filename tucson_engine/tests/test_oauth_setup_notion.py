"""Regression tests for operator OAuth setup credential handling."""

from __future__ import annotations

from pathlib import Path
import sys
from types import SimpleNamespace


SCRIPTS_PATH = Path(__file__).parents[2] / "scripts"
sys.path.insert(0, str(SCRIPTS_PATH))
import _oauth_common  # noqa: E402


def test_store_secret_version_passes_credential_through_stdin(monkeypatch) -> None:
    calls = []

    def fake_run(*args, **kwargs):
        calls.append((args, kwargs))
        return SimpleNamespace(returncode=0, stdout="Created version [3].\n", stderr="")

    monkeypatch.setattr(_oauth_common.subprocess, "run", fake_run)

    result = _oauth_common.store_secret_version(
        "project-tucson",
        "example-secret",
        "test-refresh-token",
    )

    assert result == "Created version [3]."
    assert calls == [
        (
            (
                [
                    "gcloud",
                    "secrets",
                    "versions",
                    "add",
                    "example-secret",
                    "--data-file=-",
                    "--project=project-tucson",
                ],
            ),
            {
                "input": "test-refresh-token",
                "text": True,
                "capture_output": True,
                "check": False,
            },
        )
    ]
