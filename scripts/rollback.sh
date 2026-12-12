#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

load_env
if [ -f "$STATE_FILE" ]; then
  # shellcheck disable=SC1090
  source "$STATE_FILE"
fi

ENV="${ENV:-prod}"
validate_env_name
require_broker_key
resolve_registry

if [ -z "${PREV_COLOR:-}" ] || [ -z "${PREV_TAG:-}" ]; then
  echo "ERROR: no previous release recorded in $STATE_FILE" >&2
  exit 1
fi

START_TS="$(date +%s)"
CUR_COLOR="$(active_color)"
TARGET="$PREV_COLOR"
EXPECTED="$(expected_replicas)"

if [ "$CUR_COLOR" = "$TARGET" ]; then
  echo "Already on target color=${TARGET}; nothing to roll back" >&2
  exit 0
fi

echo "Rolling back env=${ENV}: ${CUR_COLOR} -> ${TARGET} (version=${PREV_VERSION:-v1} tag=${PREV_TAG})"
if [ "$TARGET" = "green" ]; then
  export GREEN_TAG="$PREV_TAG" GREEN_VERSION="${PREV_VERSION:-v1}" GREEN_BAD_RELEASE=""
else
  export BLUE_TAG="$PREV_TAG" BLUE_VERSION="${PREV_VERSION:-v1}" BLUE_BAD_RELEASE=""
fi

dc up -d --no-deps --force-recreate "quote-$TARGET"

ready=0
for _ in $(seq 1 16); do
  if verify_color "$TARGET" "$EXPECTED" 2>/dev/null; then
    ready=1
    break
  fi
  sleep 0.5
done

if [ "$ready" -ne 1 ]; then
  echo "ERROR: rollback target quote-$TARGET failed readiness check" >&2
  exit 1
fi

switch_upstream "$TARGET"
dc stop "quote-$CUR_COLOR"
dc rm -f "quote-$CUR_COLOR"

cat <<EOF > "$STATE_FILE"
ENV=$ENV
PREV_COLOR=$CUR_COLOR
PREV_TAG=${ACTIVE_TAG:-}
PREV_VERSION=${ACTIVE_VERSION:-}
ACTIVE_COLOR=$TARGET
ACTIVE_TAG=$PREV_TAG
ACTIVE_VERSION=${PREV_VERSION:-v1}
EOF

ELAPSED="$(( $(date +%s) - START_TS ))"
echo "Rollback complete in ${ELAPSED}s: active=${TARGET} version=${PREV_VERSION:-v1} tag=${PREV_TAG}"
