#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
UPSTREAM_FILE="$ROOT_DIR/infra/nginx/upstream.conf"
STATE_FILE="$ROOT_DIR/.deploy-state"

load_env() {
  local env_file="$ROOT_DIR/.env"
  [ -f "$env_file" ] || return 0
  while IFS='=' read -r k v || [ -n "$k" ]; do
    case "$k" in ''|\#*) continue ;; esac
    k="${k#export }"
    v="${v%$'\r'}"
    v="${v#\"}"; v="${v%\"}"
    v="${v#\'}"; v="${v%\'}"
    # Preserve variables already exported in the caller environment.
    if [ -z "${!k+x}" ]; then
      export "$k=$v"
    fi
  done < "$env_file"
}

require_broker_key() {
  if [ -z "${BROKER_API_KEY:-}" ]; then
    echo "ERROR: BROKER_API_KEY must be set via environment or .env" >&2
    exit 1
  fi
}

validate_env_name() {
  case "${ENV:-prod}" in
    staging|prod) ;;
    *) echo "ERROR: ENV must be staging or prod (got '${ENV:-}')" >&2; exit 1 ;;
  esac
}

resolve_registry() {
  if [ -z "${REGISTRY_PORT:-}" ]; then
    local hdrs
    hdrs="$(curl -sI -m 1 http://localhost:5000/v2/ 2>/dev/null || true)"
    # macOS Control Center (AirPlay Receiver) binds :5000; fall back to 5001 when 5000 is non-registry.
    if [ -n "$hdrs" ] && ! printf '%s' "$hdrs" | grep -qi "Docker-Distribution-Api-Version"; then
      REGISTRY_PORT=5001
    else
      REGISTRY_PORT=5000
    fi
  fi
  export REGISTRY_PORT
  export REGISTRY="${REGISTRY:-localhost:${REGISTRY_PORT}}"
}

dc() {
  docker compose -p quote \
    -f "$ROOT_DIR/infra/compose.base.yml" \
    -f "$ROOT_DIR/infra/compose.${ENV}.yml" "$@"
}

expected_replicas() {
  if [ "$ENV" = "prod" ]; then echo 3; else echo 1; fi
}

active_color() {
  if grep -q "quote-green:8080" "$UPSTREAM_FILE"; then
    echo "green"
  else
    echo "blue"
  fi
}

other_color() {
  if [ "$1" = "blue" ]; then echo "green"; else echo "blue"; fi
}

verify_color() {
  local color="$1" expected="$2"
  local cids count status restarts cid
  cids="$(dc ps -q "quote-$color")"
  count="$(printf '%s\n' "$cids" | sed '/^$/d' | wc -l | tr -d ' ')"
  if [ "$count" -ne "$expected" ]; then
    echo "FAIL: quote-$color expected $expected container(s), found $count" >&2
    return 1
  fi
  for cid in $cids; do
    status="$(docker inspect -f '{{.State.Status}}' "$cid")"
    restarts="$(docker inspect -f '{{.RestartCount}}' "$cid")"
    if [ "$status" != "running" ] || [ "$restarts" -ne 0 ]; then
      echo "FAIL: container=$cid status=$status restarts=$restarts" >&2
      return 1
    fi
    if ! docker exec "$cid" wget -q -T 2 -O- "http://127.0.0.1:8080/depz" >/dev/null 2>&1; then
      echo "FAIL: container=$cid /depz returned non-200" >&2
      return 1
    fi
    if ! docker exec "$cid" wget -q -T 2 -O- "http://127.0.0.1:8080/quote/TCS" >/dev/null 2>&1; then
      echo "FAIL: container=$cid /quote/TCS returned non-200" >&2
      return 1
    fi
  done
  return 0
}

write_upstream() {
  local color="$1"
  cat <<EOF > "$UPSTREAM_FILE"
upstream quote_backend {
    server quote-${color}:8080;
}
EOF
}

switch_upstream() {
  write_upstream "$1"
  dc exec -T nginx nginx -s reload
}

stack_up() {
  resolve_registry
  local tag="${IMAGE_TAG:-$(git -C "$ROOT_DIR" rev-parse --short HEAD 2>/dev/null || echo dev)}"
  local version="${VERSION:-v1}"
  local ready=0

  echo "Building images for tag=${tag} (registry=${REGISTRY})..."
  docker build -f "$ROOT_DIR/docker/Dockerfile.quote" -t "${REGISTRY}/quote:${tag}" "$ROOT_DIR"
  docker build -f "$ROOT_DIR/docker/Dockerfile.ticker" -t "${REGISTRY}/ticker:${tag}" "$ROOT_DIR"

  write_upstream blue
  export BLUE_TAG="$tag" BLUE_VERSION="$version" TICKER_TAG="$tag"

  dc up -d --wait redis registry
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    curl -fsS "http://${REGISTRY}/v2/" >/dev/null 2>&1 && break
    sleep 0.5
  done
  docker push "${REGISTRY}/quote:${tag}" >/dev/null
  docker push "${REGISTRY}/ticker:${tag}" >/dev/null

  dc up -d --no-deps --force-recreate ticker quote-blue
  for _ in $(seq 1 20); do
    if verify_color blue "$(expected_replicas)" 2>/dev/null; then
      ready=1
      break
    fi
    sleep 1
  done
  [ "$ready" -eq 1 ] || { echo "ERROR: quote-blue failed initial health checks" >&2; exit 1; }

  dc up -d nginx prometheus
  local ok=0
  for _ in 1 2 3 4 5; do
    if curl -fsS http://localhost:8080/quote/TCS >/dev/null 2>&1; then
      ok=1
      break
    fi
    sleep 1
  done
  [ "$ok" -eq 1 ] || { echo "ERROR: nginx http://localhost:8080/quote/TCS check failed" >&2; exit 1; }
  echo "Stack up (env=${ENV}, active=blue, version=${version}, tag=${tag})"
  echo "Run load loop: ./scripts/loadloop.sh"
  echo "Prometheus:    http://localhost:9090"
}
