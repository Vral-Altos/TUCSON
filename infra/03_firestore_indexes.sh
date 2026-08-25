#!/usr/bin/env bash
# Composite indexes the Firestore checkpointer needs. Firestore Native mode
# auto-indexes single fields both directions, so `entries` queries (plain
# order_by(checkpoint_id)) need nothing here — only `writes`, which filters
# by checkpoint_id (equality) AND orders by idx, needs an explicit composite
# index. Idempotent: `indexes composite create` on an identical existing
# index is a no-op (returns the existing one), not an error.
set -euo pipefail
cd "$(dirname "$0")"
source lib/common.sh

log "Ensuring composite index on 'writes' collection group (checkpoint_id ASC, idx ASC)..."
gcloud firestore indexes composite create \
  --collection-group=writes \
  --field-config=field-path=checkpoint_id,order=ascending \
  --field-config=field-path=idx,order=ascending \
  --project="$PROJECT_ID"

log "Done. Check status with: gcloud firestore indexes composite list --project=$PROJECT_ID"
