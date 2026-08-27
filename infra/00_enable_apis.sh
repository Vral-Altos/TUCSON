#!/usr/bin/env bash
# Enable the GCP APIs TUCSON needs beyond what Firebase already turned on
# (firestore, identitytoolkit, fcm are already enabled on project-tucson).
# Idempotent: `gcloud services enable` is a no-op if already enabled.
set -euo pipefail
cd "$(dirname "$0")"
source lib/common.sh

log "Enabling required APIs on $PROJECT_ID..."
gcloud services enable \
  run.googleapis.com \
  secretmanager.googleapis.com \
  cloudscheduler.googleapis.com \
  artifactregistry.googleapis.com \
  cloudbuild.googleapis.com \
  calendar-json.googleapis.com \
  --project="$PROJECT_ID"

log "Done."
