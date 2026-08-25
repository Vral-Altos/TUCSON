#!/usr/bin/env bash
# Shared vars/helpers for all infra/NN_*.sh scripts. Source, don't execute.
set -euo pipefail

export PROJECT_ID="project-tucson"
export REGION="us-central1"
export LABELS="project=tucson,managed_by=gcloud-script"

log() { echo "[infra] $*" >&2; }
