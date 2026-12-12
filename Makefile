ENV ?= prod
SHA := $(shell git rev-parse --short HEAD 2>/dev/null || echo dev)
TAG ?= $(SHA)
BAD_RELEASE ?=

.PHONY: up deploy deploy-bad rollback down

up:
	@ENV="$(ENV)" VERSION="$(or $(VERSION),v1)" IMAGE_TAG="$(TAG)" bash -c 'source scripts/common.sh && load_env && validate_env_name && require_broker_key && stack_up'

deploy:
	@ENV="$(ENV)" VERSION="$(or $(VERSION),v2)" IMAGE_TAG="$(TAG)" BAD_RELEASE="$(BAD_RELEASE)" ./scripts/deploy.sh

deploy-bad:
	@ENV="$(ENV)" VERSION="$(or $(VERSION),v-bad)" IMAGE_TAG="$(TAG)" BAD_RELEASE="$(or $(BAD_RELEASE),500)" ./scripts/deploy.sh

rollback:
	@ENV="$(ENV)" ./scripts/rollback.sh

down:
	@BROKER_API_KEY="$${BROKER_API_KEY:-unused}" docker compose -p quote -f infra/compose.base.yml -f infra/compose.$(ENV).yml down --remove-orphans
	@rm -f .deploy-state
