# Hiring day: DevOps starter

Read the task PDF first. The app is written for you so you spend the hour on infrastructure.

## What is here

| Path | What it is |
|------|------------|
| `app/cmd/quote` | Go HTTP service. Reads prices from Redis. |
| `app/cmd/ticker` | Go worker. Writes 5 prices to Redis every second. |
| `scripts/loadloop.sh` | Calls `/quote/TCS` every 100 ms, prints every non-200 and every version change, summary on Ctrl-C. Use it as your zero-downtime proof. |
| `DECISIONS.md` | Fill this in. |

Use this repo as a GitHub template ("Use this template"), so your submission is your own repo.

## The app

Both binaries build from `app/` with Go 1.22+ (`go build ./cmd/quote`, `go build ./cmd/ticker`), no CGO.

### quote

| Env var | Default | Meaning |
|---------|---------|---------|
| `PORT` | `8080` | Listen port |
| `REDIS_ADDR` | `localhost:6379` | Redis host:port |
| `APP_VERSION` | `dev` | Returned in the `X-App-Version` header on every response |
| `BROKER_API_KEY` | none | Required. The process exits with code 1 if it is missing. |
| `BAD_RELEASE` | empty | `crash`: exits with code 1 about 3 s after start. `500`: every `/quote` returns 500. |
| `SHUTDOWN_TIMEOUT` | `20s` | On SIGTERM: stop accepting new connections, finish in-flight requests, exit. |

| Endpoint | Behaviour |
|----------|-----------|
| `GET /quote/{symbol}` | 200 with price; 404 unknown symbol; 503 if Redis read fails |
| `GET /healthz` | 200 while the process is running. Does not touch Redis. |
| `GET /depz` | 200 if Redis answers PING within 500 ms, else 503 |
| `GET /metrics` | Prometheus: `http_requests_total{route,code}`, `http_request_duration_seconds{route}` |

Symbols: TCS, INFY, RELIANCE, HDFCBANK, SBIN. Logs are JSON on stdout.

Which endpoint you wire to which probe is your decision. You may change the app if your design needs it; say why in DECISIONS.md.

### ticker

| Env var | Default |
|---------|---------|
| `REDIS_ADDR` | `localhost:6379` |

Keeps retrying if Redis is down.

## Quick check without any infra

```bash
redis-server --daemonize yes            # or: docker run -d -p 6379:6379 redis:7-alpine
cd app && go run ./cmd/ticker &
BROKER_API_KEY=dummy APP_VERSION=v1 go run ./cmd/quote &
../scripts/loadloop.sh
```

## What is NOT here, on purpose

Dockerfiles, Kubernetes manifests or Compose files, IaC, the GitHub Actions workflow, secrets handling, Prometheus and alert rules. That is the task.

## Submit

Push to your repo and share the link by minute 50. Paste your load loop summary from the zero-downtime release at the end of this README.
