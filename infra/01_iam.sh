#!/usr/bin/env bash
# Cloud Run service account for tucson-engine, least-privilege bindings.
# Idempotent: `gcloud iam service-accounts create` errors on "already exists"
# but we check first; `add-iam-policy-binding` is a no-op if the binding
# already holds.
set -euo pipefail
cd "$(dirname "$0")"
source lib/common.sh

SA_NAME="tucson-engine-run"
SA_EMAIL="${SA_NAME}@${PROJECT_ID}.iam.gserviceaccount.com"

if gcloud iam service-accounts describe "$SA_EMAIL" --project="$PROJECT_ID" >/dev/null 2>&1; then
  log "Service account $SA_EMAIL already exists, skipping create."
else
  log "Creating service account $SA_EMAIL..."
  gcloud iam service-accounts create "$SA_NAME" \
    --project="$PROJECT_ID" \
    --display-name="TUCSON engine (Cloud Run)"
fi

# Firestore read/write (checkpointer, digests, logs, cost ledger).
gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --member="serviceAccount:${SA_EMAIL}" \
  --role="roles/datastore.user" \
  --condition=None >/dev/null

# Secret Manager read access (Anthropic API key, MCP credentials — added Step 2+).
gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --member="serviceAccount:${SA_EMAIL}" \
  --role="roles/secretmanager.secretAccessor" \
  --condition=None >/dev/null

# OAuth refresh-token rotation persists a replacement version then retires the
# superseded credential. This role is limited to Secret Manager versions.
gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --member="serviceAccount:${SA_EMAIL}" \
  --role="roles/secretmanager.secretVersionManager" \
  --condition=None >/dev/null

# Standard Cloud Run runtime needs: logging + metrics.
gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --member="serviceAccount:${SA_EMAIL}" \
  --role="roles/logging.logWriter" \
  --condition=None >/dev/null

gcloud projects add-iam-policy-binding "$PROJECT_ID" \
  --member="serviceAccount:${SA_EMAIL}" \
  --role="roles/monitoring.metricWriter" \
  --condition=None >/dev/null

log "IAM bindings applied for $SA_EMAIL."
