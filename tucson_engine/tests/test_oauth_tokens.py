from __future__ import annotations

from tucson_engine.mcp._oauth_tokens import (
    OAuthClientCredentials,
    RotatingOAuthTokenProvider,
    SecretValue,
    SecretVersionMetadata,
)


class _FakeSecretStore:
    def __init__(self, value: str) -> None:
        self.current = SecretValue("projects/p/secrets/s/versions/1", value)
        self.versions = {
            self.current.version_name: {"value": value, "state": "ENABLED"},
        }
        self.next_version = 2
        self.destroyed: list[str] = []

    def access_latest(self, secret_name: str) -> SecretValue:  # pragma: no cover - protocol shape
        return self.current

    def add_version(self, secret_name: str, value: str) -> SecretVersionMetadata:
        version_name = f"projects/p/secrets/s/versions/{self.next_version}"
        self.next_version += 1
        self.versions[version_name] = {"value": value, "state": "ENABLED"}
        self.current = SecretValue(version_name, value)
        return SecretVersionMetadata(name=version_name, state="ENABLED")

    def list_versions(self, secret_name: str) -> list[SecretVersionMetadata]:
        return [
            SecretVersionMetadata(name=name, state=data["state"])
            for name, data in self.versions.items()
        ]

    def destroy_version(self, version_name: str) -> None:
        self.versions[version_name]["state"] = "DESTROYED"
        self.destroyed.append(version_name)


def test_rotating_provider_persists_new_refresh_token_before_reuse():
    store = _FakeSecretStore("refresh-v1")
    calls: list[str] = []
    now = 1_000.0

    def exchange(refresh_token: str) -> dict[str, object]:
        calls.append(refresh_token)
        return {
            "access_token": "access-v1",
            "token_type": "Bearer",
            "expires_in": 300,
            "refresh_token": "refresh-v2",
        }

    provider = RotatingOAuthTokenProvider(
        "secret",
        OAuthClientCredentials(client_id="cid", token_endpoint="https://example.test/token"),
        secret_store=store,
        token_exchange=exchange,
        time_fn=lambda: now,
    )

    assert provider.get_access_token() == "access-v1"
    assert provider.get_access_token() == "access-v1"
    assert calls == ["refresh-v1"]
    assert store.current.value == "refresh-v2"
    assert store.destroyed == ["projects/p/secrets/s/versions/1"]


def test_rotating_provider_skips_secret_write_when_refresh_token_does_not_rotate():
    store = _FakeSecretStore("refresh-v1")
    provider = RotatingOAuthTokenProvider(
        "secret",
        OAuthClientCredentials(client_id="cid", token_endpoint="https://example.test/token"),
        secret_store=store,
        token_exchange=lambda refresh_token: {
            "access_token": "access-v1",
            "token_type": "Bearer",
            "expires_in": 300,
        },
        time_fn=lambda: 1_000.0,
    )

    assert provider.get_access_token() == "access-v1"
    assert store.current.value == "refresh-v1"
    assert store.destroyed == []
