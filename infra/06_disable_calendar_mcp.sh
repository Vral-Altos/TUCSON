#!/usr/bin/env bash
# Retire the Calendar MCP Preview API after switching TUCSON to Calendar API v3.
# Idempotent: disabling an already-disabled service succeeds.
set -euo pipefail
cd "$(dirname "$0")"
source lib/common.sh

log "Disabling unused Calendar MCP Preview API on $PROJECT_ID..."
gcloud services disable calendarmcp.googleapis.com --project="$PROJECT_ID" --quiet
log "Done."
