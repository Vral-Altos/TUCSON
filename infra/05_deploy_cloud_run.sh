#!/usr/bin/env bash
# Build (via Cloud Build, using tucson_engine/Dockerfile) and deploy
# tucson-engine to Cloud Run. Idempotent: `gcloud run deploy` updates the
# existing service in place if it already exists.
#
# --allow-unauthenticated: Cloud Run's own IAM invoker check is deliberately
# left open. The real auth boundary is application-level Firebase ID-token
# verification + the single-operator allowlist (auth/firebase.py) on every
# route except /health — not Cloud Run IAM. This keeps the Flutter PWA (a
# public HTTPS client, not a GCP-authenticated caller) able to reach the
# service at all.
set -euo pipefail
cd "$(dirname "$0")"
source lib/common.sh

SA_EMAIL="tucson-engine-run@${PROJECT_ID}.iam.gserviceaccount.com"

log "Deploying tucson-engine from source (../tucson_engine)..."
gcloud run deploy tucson-engine \
  --source="../tucson_engine" \
  --project="$PROJECT_ID" \
  --region="$REGION" \
  --service-account="$SA_EMAIL" \
  --min-instances=0 \
  --max-instances=2 \
  --allow-unauthenticated \
  --labels="$LABELS" \
  --set-env-vars="TUCSON_GCP_PROJECT=${PROJECT_ID}"

log "Deployed. URL:"
gcloud run services describe tucson-engine \
  --project="$PROJECT_ID" --region="$REGION" \
  --format="value(status.url)"
