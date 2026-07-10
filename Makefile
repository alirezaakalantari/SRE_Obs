.DEFAULT_GOAL := help
COMPOSE := docker compose

# Port defaults (overridable). .env values take precedence and are exported so
# both the recipes below and docker compose substitution see the same values.
API_PORT ?= 8080
METRICS_PORT ?= 2112
PROMETHEUS_PORT ?= 9090
GRAFANA_PORT ?= 3000
ALERTMANAGER_PORT ?= 9093
WEBHOOK_PORT ?= 5001
-include .env
export

.PHONY: help up down logs build load spike chaos calm status fmt test lint prom-reload

help: ## Show this help
	@echo SRE Observability Stack - make targets:
	@echo   up          Build and start the full stack
	@echo   down        Stop the stack and remove volumes
	@echo   logs        Tail api-service + prometheus logs
	@echo   build       Build images without starting
	@echo   load        Run loadgen in normal mode
	@echo   spike       Trigger a traffic spike
	@echo   chaos       Enable chaos mode - fires error-budget alerts
	@echo   calm        Recover the system back to normal
	@echo   status      Show container status and service URLs
	@echo   prom-reload Hot-reload Prometheus rules
	@echo   fmt / test / lint   Go formatting, tests, linting

up: ## Build and start the full stack
	$(COMPOSE) up --build -d
	@echo API      http://localhost:$(API_PORT)/books
	@echo Metrics  http://localhost:$(METRICS_PORT)/metrics
	@echo Prom     http://localhost:$(PROMETHEUS_PORT)
	@echo Grafana  http://localhost:$(GRAFANA_PORT) (admin/admin)
	@echo Alertmgr http://localhost:$(ALERTMANAGER_PORT)

down: ## Stop the stack and remove volumes
	$(COMPOSE) down -v

logs: ## Tail key service logs
	$(COMPOSE) logs -f api-service prometheus

build: ## Build images without starting
	$(COMPOSE) build

load: export LOADGEN_MODE=normal
load: ## Run loadgen in normal mode (~30 RPS)
	$(COMPOSE) up -d --force-recreate loadgen

spike: export LOADGEN_MODE=spike
spike: ## Trigger a traffic spike (watch Grafana)
	$(COMPOSE) up -d --force-recreate loadgen

chaos: export CHAOS_MODE=true
chaos: export LOADGEN_MODE=chaos
chaos: ## Enable chaos mode — fires error-budget alerts
	$(COMPOSE) up -d --force-recreate api-service loadgen
	@echo Chaos engaged. Watch http://localhost:$(ALERTMANAGER_PORT) and: docker compose logs -f webhook-logger

calm: export CHAOS_MODE=false
calm: export LOADGEN_MODE=normal
calm: ## Recover the system back to normal
	$(COMPOSE) up -d --force-recreate api-service loadgen

status: ## Show container status and service URLs
	$(COMPOSE) ps
	@echo Prometheus targets  http://localhost:$(PROMETHEUS_PORT)/targets
	@echo Active alerts       http://localhost:$(ALERTMANAGER_PORT)/#/alerts

prom-reload: ## Hot-reload Prometheus rules
	curl -X POST http://localhost:$(PROMETHEUS_PORT)/-/reload

fmt: ## Format Go code
	go fmt ./...
	-goimports -w .

test: ## Run tests with the race detector
	go test -race ./...

lint: ## Run golangci-lint
	golangci-lint run ./...
