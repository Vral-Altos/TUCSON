from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    """Runtime configuration, sourced from environment variables.

    Cloud Run injects GOOGLE_CLOUD_PROJECT automatically; everything else
    is set via `gcloud run deploy --set-env-vars` (infra/05_deploy_cloud_run.sh)
    or Secret Manager (infra/02_secrets.sh, added in a later step).
    """

    gcp_project: str = "project-tucson"
    firestore_database: str = "(default)"
    operator_email: str = "siddharth.chitikela@gmail.com"

    model_haiku: str = "claude-haiku-4-5"
    model_sonnet: str = "claude-sonnet-5"

    anthropic_api_key: str | None = None

    model_config = SettingsConfigDict(env_prefix="TUCSON_")


settings = Settings()
