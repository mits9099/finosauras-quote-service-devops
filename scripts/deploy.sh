#!/usr/bin/env bash
set -euo pipefail

source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

ENV="${ENV:-prod}"
VERSION="${VERSION:-${APP_VERSION:-v2}}"
IMAGE_TAG="${IMAGE_TAG:-$(git -C "$ROOT_DIR" rev-parse --short HEAD 2>/dev/null || echo dev)}"

load_env
validate_env_name
require_broker_key
resolve_registry

if [ "$IMAGE_TAG" = "latest" ]; then
  echo "ERROR: refusing to deploy :latest; pass a commit SHA tag" >&2
  exit 1
fi

ACTIVE="$(active_color)"
TARGET="$(other_color "$ACTIVE")"
EXPECTED="$(expected_replicas)"

# Capture currently running active image/version before rollout for instant rollback.
PREV_CID="$(dc ps -q "quote-$ACTIVE" | head -n 1 || true)"
PREV_TAG=""
PREV_VERSION=""
if [ -n "$PREV_CID" ]; then
  PREV_IMAGE="$(docker inspect -f '{{.Config.Image}}' "$PREV_CID")"
  PREV_TAG="${PREV_IMAGE##*:}"
  PREV_VERSION="$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$PREV_CID" | awk -F= '$1=="APP_VERSION"{print $2}')"
fi

if ! docker image inspect "${REGISTRY}/quote:${IMAGE_TAG}" >/dev/null 2>&1; then
  if ! docker pull "${REGISTRY}/quote:${IMAGE_TAG}" >/dev/null 2>&1; then
    echo "Building ${REGISTRY}/quote:${IMAGE_TAG}"
    docker build -f "$ROOT_DIR/docker/Dockerfile.quote" -t "${REGISTRY}/quote:${IMAGE_TAG}" "$ROOT_DIR"
    if curl -fsS "http://${REGISTRY}/v2/" >/dev/null 2>&1; then
      docker push "${REGISTRY}/quote:${IMAGE_TAG}" >/dev/null
    fi
  fi
fi

echo "Deploying version=${VERSION} tag=${IMAGE_TAG} env=${ENV} active=${ACTIVE} -> target=${TARGET}"
if [ "$TARGET" = "green" ]; then
  export GREEN_TAG="$IMAGE_TAG" GREEN_VERSION="$VERSION" GREEN_BAD_RELEASE="${BAD_RELEASE:-}"
else
  export BLUE_TAG="$IMAGE_TAG" BLUE_VERSION="$VERSION" BLUE_BAD_RELEASE="${BAD_RELEASE:-}"
fi

dc up -d --no-deps --force-recreate "quote-$TARGET"

# Wait 5s so BAD_RELEASE=crash (~3s) exits before traffic switches.
sleep 5
if ! verify_color "$TARGET" "$EXPECTED"; then
  echo "ROLLOUT ABORTED: quote-$TARGET failed pre-traffic gate; tearing down quote-$TARGET (quote-$ACTIVE untouched)" >&2
  dc rm -sf "quote-$TARGET"
  exit 1
fi

switch_upstream "$TARGET"
echo "Switched Nginx upstream to quote-${TARGET}:8080 (version=${VERSION} tag=${IMAGE_TAG})"

if [ -n "$PREV_TAG" ]; then
  cat <<EOF > "$STATE_FILE"
ENV=$ENV
PREV_COLOR=$ACTIVE
PREV_TAG=$PREV_TAG
PREV_VERSION=${PREV_VERSION:-v1}
ACTIVE_COLOR=$TARGET
ACTIVE_TAG=$IMAGE_TAG
ACTIVE_VERSION=$VERSION
EOF
fi

# Give reloaded Nginx workers time to finish routing before draining old containers.
sleep 2
dc stop "quote-$ACTIVE"
dc rm -f "quote-$ACTIVE"
echo "Deploy complete: active=${TARGET} version=${VERSION} tag=${IMAGE_TAG}"
