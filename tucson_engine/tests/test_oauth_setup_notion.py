"""Regression tests for the operator-facing Notion OAuth setup script."""

from __future__ import annotations

import importlib.util
from pathlib import Path
from types import SimpleNamespace


SCRIPT_PATH = Path(__file__).parents[2] / "scripts" / "oauth_setup_notion.py"
SPEC = importlib.util.spec_from_file_location("oauth_setup_notion", SCRIPT_PATH)
assert SPEC and SPEC.loader
oauth_setup_notion = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(oauth_setup_notion)


def test_store_secret_version_passes_credential_through_stdin(monkeypatch) -> None:
    calls = []

    def fake_run(*args, **kwargs):
        calls.append((args, kwargs))
        return SimpleNamespace(returncode=0, stdout="Created version [3].\n", stderr="")

    monkeypatch.setattr(oauth_setup_notion.subprocess, "run", fake_run)

    result = oauth_setup_notion._store_secret_version("example-secret", "test-refresh-token")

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
