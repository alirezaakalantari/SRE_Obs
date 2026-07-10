# SRE Portfolio Project
## Observable Go Service with Prometheus & Grafana
**Project Blueprint & Technical Specification — Version 1.0 | Junior SRE Portfolio**

**Stack:** Go 1.22 · Docker · Prometheus · Grafana · Alertmanager · Make

---

# 1. Project Overview

This project is a production-grade observability stack centred around a realistic Go HTTP service. It is designed as a portfolio piece that demonstrates the core competencies of a Site Reliability Engineer: service instrumentation, golden-signal monitoring, SLI/SLO definition, alerting, and infrastructure-as-code discipline.

The entire stack is orchestrated with Docker Compose and can be brought up with a single command. A companion traffic-generator service continuously exercises the API so that dashboards and alerts are live from the moment the stack starts.

> **Why this project stands out:**
> - End-to-end observability: from HTTP request to Grafana panel in one repo
> - SLI/SLO definitions with error-budget burn-rate alerting (multi-window, multi-burn-rate)
> - Everything is code: dashboards provisioned, alerts as YAML, no manual clicking
> - Chaos mode built into the Makefile to show alerting in action during demos
> - Interview-ready: each design decision maps to an SRE concept you can explain

## 1.1 Project Name & Repository Layout

Suggested repository name: `sre-observability-stack`

| Path | Purpose |
|---|---|
| `cmd/api/main.go` | Entry point for the Go HTTP service |
| `cmd/loadgen/main.go` | Traffic generator binary |
| `internal/handler/` | HTTP handler implementations |
| `internal/metrics/` | Prometheus metric definitions and helpers |
| `internal/middleware/` | Request logging, metrics middleware |
| `docker-compose.yml` | Full stack definition |
| `prometheus/` | prometheus.yml, alert rules, recording rules |
| `grafana/` | Provisioning datasources + dashboard JSON |
| `alertmanager/` | alertmanager.yml routing config |
| `Makefile` | Developer shortcuts (up, load, chaos, down, logs) |
| `README.md` | Architecture diagram, quickstart, SLO table |

---

# 2. Architecture

## 2.1 Container Topology

All containers share a single Docker bridge network (`observability-net`). Prometheus scrapes metrics by reaching each container on its internal DNS name.

```
[ loadgen ]  ──HTTP──>  [ api-service :8080 ]
                              |
                        /metrics (prom format)
                              |
                    [ prometheus :9090 ]
                         /          \
              [ alertmanager ]   [ grafana :3000 ]
                     |
              [ webhook-logger ]  (catches alerts)
```

## 2.2 Container Reference

| Container | Image Base | Port(s) | Role |
|---|---|---|---|
| api-service | Go 1.22 (alpine) | 8080 / 2112 | Business logic + /metrics |
| loadgen | Go 1.22 (alpine) | internal only | HTTP traffic generator |
| prometheus | prom/prometheus | 9090 | Metrics storage & alerting |
| grafana | grafana/grafana | 3000 | Dashboards (provisioned) |
| alertmanager | prom/alertmanager | 9093 | Alert routing |
| webhook-logger | Go / python slim | 5001 | Receives alert webhooks |

---

# 3. Go API Service

## 3.1 Domain — Book Store API

A simple but realistic book-store domain gives the service meaningful endpoints without over-complicating the code. The domain is intentionally thin; the focus is on instrumentation, not business logic.

| Endpoint | Description |
|---|---|
| `GET  /health` | Liveness probe — returns `{status: ok}` instantly |
| `GET  /ready` | Readiness probe — checks in-memory store is initialised |
| `GET  /books` | List all books (supports `?genre=` filter) |
| `GET  /books/{id}` | Fetch a single book by ID |
| `POST /books` | Create a book (validates JSON body) |
| `POST /orders` | Place an order — slow path, simulates DB write latency |
| `GET  /orders/{id}` | Fetch order status |
| `DELETE /books/{id}` | Delete a book — occasionally returns 500 for chaos mode |

## 3.2 Instrumentation — The Four Golden Signals

The metrics middleware wraps every handler and records the four golden signals automatically. Application-specific metrics are registered in `internal/metrics/`.

| Signal | Metric Name | Type | Notes |
|---|---|---|---|
| Latency | `http_request_duration_seconds` | Histogram (0.005–10s buckets) | Per-endpoint p50/p95/p99 |
| Traffic | `http_requests_total` | Counter | By method, path, status |
| Errors | `http_requests_total{status=~"5.."}` | Counter (derived) | 5xx rate per endpoint |
| Saturation | `go_goroutines`, `process_resident_memory_bytes` | Gauge (runtime) | Resource pressure signals |

## 3.3 Additional Application Metrics

| Metric | Description |
|---|---|
| `books_in_store` | Gauge — current number of books in the in-memory store |
| `orders_processed_total` | Counter — orders by status (placed / fulfilled / failed) |
| `order_processing_duration_seconds` | Histogram — latency of the slow order path |
| `http_requests_in_flight` | Gauge — concurrent requests being processed right now |

## 3.4 Dockerfile (api-service)

Multi-stage build to keep the final image small:

```dockerfile
# Stage 1 — build
FROM golang:1.22-alpine AS builder
WORKDIR /app
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -o api ./cmd/api

# Stage 2 — runtime
FROM alpine:3.19
RUN addgroup -S app && adduser -S app -G app
COPY --from=builder /app/api /usr/local/bin/api
USER app
EXPOSE 8080 2112
ENTRYPOINT ["api"]
```

---

# 4. Traffic Generator (loadgen)

## 4.1 Purpose

The loadgen container runs continuously inside the stack and sends realistic traffic to the API. It makes dashboards live immediately and allows the developer to trigger different traffic patterns for demos.

## 4.2 Traffic Modes

The generator reads a `MODE` environment variable and behaves accordingly:

| MODE | Behaviour |
|---|---|
| `normal` (default) | Steady ~30 RPS across all endpoints. ~1% error rate. |
| `spike` | Ramps to 300 RPS over 30 s, holds for 60 s, ramps back down. |
| `chaos` | Sends bursts of malformed requests and forced-error paths. Error rate >20%. |
| `canary` | Gradually shifts traffic from /books to /orders to simulate a deployment. |

## 4.3 Implementation Notes

- Written in Go using goroutines and a configurable worker pool.
- Records its own Prometheus metrics (`loadgen_requests_sent_total`, `loadgen_rps_current`).
- Respects backpressure — backs off exponentially on connection refused.
- Logs each request to stdout in structured JSON for easy `tail -f` debugging.
- Accepts ENV vars: `TARGET_URL`, `MODE`, `WORKERS`, `REQUESTS_PER_SEC`.

---

# 5. Prometheus Configuration

## 5.1 prometheus.yml

| Job name | Target |
|---|---|
| `api-service` | `api-service:2112` (dedicated metrics port) — 15 s interval |
| `loadgen` | `loadgen:2113` — 15 s interval |
| `prometheus` | `localhost:9090` (self-scrape) — 30 s interval |
| `alertmanager` | `alertmanager:9093` — 30 s interval |

## 5.2 Recording Rules

Recording rules pre-compute expensive queries so dashboards stay fast. File: `prometheus/rules/recording.yml`

```yaml
groups:
  - name: sre_stack_recordings
    interval: 30s
    rules:
      # Success rate over 5m window
      - record: job:http_request_success_rate:5m
        expr: |
          sum(rate(http_requests_total{status!~"5.."}[5m])) by (job)
          /
          sum(rate(http_requests_total[5m])) by (job)

      # Request rate by endpoint
      - record: job_handler:http_request_rate:5m
        expr: sum(rate(http_requests_total[5m])) by (job, handler)

      # p99 latency per endpoint
      - record: job_handler:http_request_duration_p99:5m
        expr: |
          histogram_quantile(0.99,
            sum(rate(http_request_duration_seconds_bucket[5m]))
            by (le, job, handler))
```

## 5.3 Alert Rules

File: `prometheus/rules/alerts.yml` — three severity tiers:

### 5.3.1 Availability Alerts

| Alert Name | Condition | Severity | Meaning |
|---|---|---|---|
| `HighErrorRate` | error rate > 1% for 5 min | warning | SLO window breach starting |
| `CriticalErrorRate` | error rate > 5% for 2 min | critical | Immediate page — SLO at risk |
| `ServiceDown` | `up == 0` for 1 min | critical | Container not scraped |

### 5.3.2 Latency Alerts

| Alert Name | Condition | Severity | Meaning |
|---|---|---|---|
| `HighP99Latency` | p99 > 500 ms for 5 min | warning | Tail latency degraded |
| `CriticalP99Latency` | p99 > 2 s for 2 min | critical | User-visible slowness |

### 5.3.3 Error Budget Burn Rate (Multi-Window)

These are the advanced alerts that show SRE maturity. They fire when the error budget is burning faster than it can be replenished.

| Alert Name | Condition | Severity | Meaning |
|---|---|---|---|
| `ErrorBudgetBurnFast` | 14x burn rate over 1h AND 5h | critical | Budget gone in < 3 days |
| `ErrorBudgetBurnSlow` | 3x burn rate over 6h AND 24h | warning | Budget gone in < 2 weeks |

```yaml
# Example: fast burn alert
- alert: ErrorBudgetBurnFast
  expr: |
    (
      job:http_request_success_rate:1h < (1 - 14 * (1 - 0.999))
    ) and (
      job:http_request_success_rate:5h < (1 - 14 * (1 - 0.999))
    )
  for: 2m
  labels:
    severity: critical
  annotations:
    summary: "Error budget burning at 14x rate"
    description: "At this rate, the monthly error budget will be exhausted in < 3 days."
```

---

# 6. SLI & SLO Definitions

## 6.1 What are SLIs and SLOs?

A **Service Level Indicator (SLI)** is a quantitative measure of service behaviour. A **Service Level Objective (SLO)** is a target range for that measure. Together they describe what "good" looks like, and the **error budget** defines how much "bad" you can tolerate before you must stop shipping features and focus on reliability.

## 6.2 Defined SLOs for this Project

| SLO Name | SLI (Prometheus Expression) | Target | Window | Error Budget |
|---|---|---|---|---|
| Availability | `rate(http_requests_total{status!~"5.."}[28d]) / rate(http_requests_total[28d])` | 99.9% | 28 days | 43.2 min/month |
| Read Latency | `histogram_quantile(0.95, rate(http_request_duration_seconds_bucket{handler="/books"}[5m]))` | < 200 ms | Rolling 5 min | N/A |
| Write Latency | `histogram_quantile(0.95, rate(http_request_duration_seconds_bucket{handler="/orders"}[5m]))` | < 500 ms | Rolling 5 min | N/A |
| Order Success | `rate(orders_processed_total{status="fulfilled"}[28d]) / rate(orders_processed_total[28d])` | 99.5% | 28 days | 3.6 h/month |

## 6.3 Error Budget Tracking

The Grafana dashboard includes an Error Budget panel that shows:

- Total budget for the month (in minutes of downtime).
- Budget consumed so far (derived from actual error rate).
- Budget remaining as a percentage — displayed as a stat panel with colour thresholds.
- Burn rate trend over the last 24 h — a time series showing acceleration or recovery.

> **Interview talking point — Why 28 days instead of a calendar month?**
> A 28-day rolling window is Prometheus-friendly and keeps the SLO consistent regardless of month length. It also means you can observe trend changes in real time: if error rate spikes today, the 28-day window starts degrading immediately rather than waiting for a calendar reset.

---

# 7. Grafana Dashboards

## 7.1 Provisioning (Dashboard-as-Code)

Grafana is configured entirely via YAML files in `grafana/provisioning/`. No manual setup is required. On startup Grafana imports the datasource (Prometheus) and all dashboards automatically.

| File | Purpose |
|---|---|
| `grafana/provisioning/datasources/prometheus.yml` | Defines the Prometheus datasource |
| `grafana/provisioning/dashboards/dashboard.yml` | Tells Grafana where to find dashboard JSON |
| `grafana/dashboards/sre-overview.json` | Main SRE dashboard (version-controlled) |
| `grafana/dashboards/error-budget.json` | Error budget + burn rate dashboard |

## 7.2 Dashboard 1 — SRE Overview

**Row 1 — Golden Signals (stat panels at a glance):**
- Current request rate (RPS)
- Error rate % (last 5 min) — red if > 1%
- p95 latency (ms) — amber if > 200 ms, red if > 500 ms
- Active goroutines

**Row 2 — Traffic & Errors (time series):**
- Requests per second by endpoint (stacked area chart)
- HTTP status code breakdown (200 / 4xx / 5xx — stacked bar)
- Error rate (%) with SLO threshold line at 0.1%

**Row 3 — Latency Distribution:**
- p50 / p95 / p99 latency per endpoint (multi-line time series)
- Heatmap of request duration (shows latency distribution over time)

**Row 4 — Saturation:**
- Go runtime goroutine count
- Heap memory in use vs. allocated
- Requests in flight (gauge)

## 7.3 Dashboard 2 — Error Budget

- Error budget remaining this month (big stat panel, green/amber/red)
- Burn rate over 1 h, 6 h, 24 h windows (three time series panels)
- Days until budget exhausted at current burn rate (derived calculation)
- Alert history table — when alerts fired and for how long

---

# 8. Alertmanager

## 8.1 Routing Logic

`alertmanager/alertmanager.yml` defines a simple two-route tree:

```yaml
route:
  group_by: [alertname, job]
  group_wait:      30s
  group_interval:  5m
  repeat_interval: 12h
  receiver: webhook-default
  routes:
    - match:
        severity: critical
      receiver: webhook-critical
      group_wait: 10s   # page faster for critical
```

## 8.2 Receivers

| Receiver | Destination |
|---|---|
| `webhook-default` | POST to `http://webhook-logger:5001/alert` — logs warning/info alerts |
| `webhook-critical` | POST to `http://webhook-logger:5001/critical` — logs critical, adds emoji header |

The webhook-logger is a tiny Go HTTP server that prints received alert payloads to stdout. This makes it easy to observe the full alert lifecycle during a demo without needing a real PagerDuty/Slack integration.

---

# 9. Docker Compose

## 9.1 docker-compose.yml

```yaml
version: '3.9'

networks:
  observability-net:

volumes:
  prometheus-data:
  grafana-data:

services:

  api-service:
    build: .
    ports: ["8080:8080", "2112:2112"]
    networks: [observability-net]
    healthcheck:
      test: ["CMD", "wget", "-qO-", "http://localhost:8080/health"]
      interval: 10s
      timeout:  3s
      retries:  3
    environment:
      - CHAOS_MODE=${CHAOS_MODE:-false}
      - LOG_LEVEL=info

  loadgen:
    build: { context: ., dockerfile: cmd/loadgen/Dockerfile }
    networks: [observability-net]
    environment:
      - TARGET_URL=http://api-service:8080
      - MODE=${LOADGEN_MODE:-normal}
      - WORKERS=10
    depends_on:
      api-service: { condition: service_healthy }

  prometheus:
    image: prom/prometheus:latest
    ports: ["9090:9090"]
    volumes:
      - ./prometheus:/etc/prometheus:ro
      - prometheus-data:/prometheus
    networks: [observability-net]
    command:
      - --config.file=/etc/prometheus/prometheus.yml
      - --storage.tsdb.retention.time=7d
      - --web.enable-lifecycle

  grafana:
    image: grafana/grafana:latest
    ports: ["3000:3000"]
    volumes:
      - grafana-data:/var/lib/grafana
      - ./grafana/provisioning:/etc/grafana/provisioning:ro
      - ./grafana/dashboards:/var/lib/grafana/dashboards:ro
    environment:
      - GF_SECURITY_ADMIN_PASSWORD=admin
      - GF_AUTH_ANONYMOUS_ENABLED=true
    networks: [observability-net]

  alertmanager:
    image: prom/alertmanager:latest
    ports: ["9093:9093"]
    volumes:
      - ./alertmanager:/etc/alertmanager:ro
    networks: [observability-net]

  webhook-logger:
    build: { context: ., dockerfile: cmd/webhook/Dockerfile }
    ports: ["5001:5001"]
    networks: [observability-net]
```

---

# 10. Makefile

The Makefile is the single interface for every developer workflow. It is also demo-friendly — a recruiter or interviewer can run `make up` and see a live system in under two minutes.

| Target | Action |
|---|---|
| `make up` | `docker compose up --build -d` — starts the full stack |
| `make down` | `docker compose down -v` — tears everything down including volumes |
| `make logs` | `docker compose logs -f api-service prometheus` — tails key logs |
| `make load` | Sets `LOADGEN_MODE=normal` and restarts loadgen |
| `make spike` | Sets `LOADGEN_MODE=spike` — triggers traffic spike, watch Grafana |
| `make chaos` | Sets `CHAOS_MODE=true` + `LOADGEN_MODE=chaos` — fires error budget alerts |
| `make calm` | Resets `CHAOS_MODE=false` + `LOADGEN_MODE=normal` — recovers system |
| `make status` | Prints all container health, Prometheus targets, and active alerts |
| `make fmt` | Runs `go fmt ./...` and `goimports` |
| `make test` | Runs `go test ./...` with race detector |
| `make lint` | Runs `golangci-lint` with project config |
| `make prom-reload` | `curl -X POST http://localhost:9090/-/reload` — hot-reloads rules |

---

# 11. Implementation Guide for Claude Code

This section provides the ordered task list that Claude Code should follow to build the project. Each phase produces a working, runnable state so progress can be verified incrementally.

## Phase 1 — Repository Scaffold
1. Create repository structure as shown in Section 1.2.
2. Initialise Go module: `go mod init github.com/<user>/sre-observability-stack`
3. Add go.mod dependencies: `net/http`, `prometheus/client_golang`, `chi` (router), `zap` (logging).
4. Create a stub `main.go` that starts an HTTP server on `:8080` and a metrics server on `:2112`.
5. Write the Dockerfile (multi-stage as in Section 3.4).
6. Write `docker-compose.yml` with only `api-service` and `prometheus` to verify scraping works.

## Phase 2 — API Handlers
1. Implement the in-memory book store (`map` protected by `sync.RWMutex`).
2. Implement all handlers from Section 3.1.
3. Add input validation and appropriate HTTP status codes.
4. Seed the store with 20 sample books on startup.

## Phase 3 — Instrumentation
1. Create `internal/metrics/metrics.go` — register all metrics from Section 3.2 and 3.3.
2. Write the metrics middleware (wraps `http.Handler`, records duration + status).
3. Attach middleware to the router.
4. Add the `CHAOS_MODE` flag: when true, `DELETE /books/{id}` returns 500 ~30% of the time.
5. Verify `/metrics` endpoint returns expected metric families in Prometheus format.

## Phase 4 — Traffic Generator
1. Implement `cmd/loadgen/main.go` with worker pool.
2. Support the four `MODE` values from Section 4.2.
3. Expose loadgen metrics on `:2113`.
4. Write loadgen Dockerfile.
5. Add loadgen to `docker-compose.yml`.

## Phase 5 — Prometheus Rules & Alerts
1. Write `prometheus/prometheus.yml` with all scrape jobs.
2. Write `prometheus/rules/recording.yml` (Section 5.2).
3. Write `prometheus/rules/alerts.yml` (Section 5.3 — all three tiers).
4. Verify rules load: `make prom-reload` and check `http://localhost:9090/rules`.

## Phase 6 — Alertmanager & Webhook Logger
1. Write `alertmanager/alertmanager.yml` (Section 8.1).
2. Implement `cmd/webhook/main.go` — tiny HTTP server that pretty-prints POST bodies.
3. Add `alertmanager` and `webhook-logger` to `docker-compose.yml`.
4. Run `make chaos` and verify alerts appear in Alertmanager UI and webhook-logger logs.

## Phase 7 — Grafana Dashboards
1. Write `grafana/provisioning/datasources/prometheus.yml`.
2. Write `grafana/provisioning/dashboards/dashboard.yml`.
3. Build `sre-overview.json` dashboard (Section 7.2) — export from Grafana UI then commit.
4. Build `error-budget.json` dashboard (Section 7.3).
5. Verify both dashboards appear automatically after `make down && make up`.

## Phase 8 — Developer Experience
1. Write the full Makefile (Section 10).
2. Write `README.md` with architecture diagram, quickstart, and SLO table.
3. Add `.env.example` with `CHAOS_MODE` and `LOADGEN_MODE` documented.
4. Add `golangci-lint` config (`.golangci.yml`).
5. Run `make test` and `make lint` — fix all issues.

---

# 12. Resume & Interview Talking Points

## 12.1 Resume Bullet Points

- Designed and deployed a containerised observability stack (Go, Prometheus, Grafana, Alertmanager) using Docker Compose, demonstrating end-to-end metrics collection and alerting.
- Defined SLIs and SLOs for availability (99.9%) and latency (p95 < 200 ms); implemented multi-window error-budget burn-rate alerts following Google SRE best practices.
- Instrumented a Go HTTP service with the Prometheus client library recording the four golden signals: latency, traffic, errors, and saturation.
- Provisioned Grafana dashboards as code (JSON + YAML) ensuring zero-click reproducibility across environments.
- Built a configurable traffic generator in Go supporting normal, spike, and chaos modes to validate alerting rules and demonstrate system behaviour under load.

## 12.2 Likely Interview Questions

| Question | Strong Answer |
|---|---|
| What is the difference between an SLI and an SLO? | An SLI measures what is happening (e.g. error rate). An SLO is the target you set for that measure (e.g. error rate < 0.1%). The gap between perfect and your SLO target is your error budget. |
| Why use a histogram instead of a gauge for latency? | Histograms let you compute percentiles (p95, p99) across aggregated data. A gauge only stores the current value; you cannot derive percentiles from it after the fact. |
| What is a burn rate alert and why is it better than a simple threshold? | A burn rate alert fires when you are consuming your error budget N times faster than sustainable. It fires earlier than a raw threshold and is proportional to impact — a 14x burn rate is far more urgent than a 1.1x burn rate, even if the raw error rate is the same. |
| Why use recording rules? | Expensive PromQL expressions (percentile calculations over long windows) are pre-computed by recording rules on a schedule. Dashboards then query the cheaper pre-computed metric instead of recomputing on every panel refresh. |
| How would you add a new endpoint to monitoring? | Because the metrics middleware wraps all handlers automatically, a new endpoint is instrumented immediately. You would add a new recording rule for its specific p99 target and a new alert if it has a separate SLO. |

---

# 13. Extension Ideas (Level Up)

Once the core project is complete, these extensions add further depth:

| Extension | Description |
|---|---|
| OpenTelemetry traces | Add distributed tracing with the OTel Go SDK and a Jaeger container. Link trace IDs from logs to Grafana Tempo. |
| Loki log aggregation | Ship structured JSON logs from the API into Grafana Loki. Build a Grafana dashboard that correlates logs and metrics side by side. |
| GitHub Actions CI | Add a workflow that runs `go test`, `go vet`, `golangci-lint`, and validates prometheus rule syntax (`promtool check rules`). |
| Kubernetes migration | Port `docker-compose.yml` to Kubernetes manifests (Deployments, Services, ConfigMaps). Deploy to a local `kind` cluster. |
| Postgres backend | Replace the in-memory store with a Postgres container. Add `db_query_duration_seconds` histogram and connection pool metrics. |
| SLO reporting script | Write a Go or Python script that queries Prometheus and prints a monthly SLO compliance report to stdout (useful for stakeholder reporting demos). |

---

*Good luck with the build! Run `make chaos`, watch the alerts fire, and tell the story in your interview.*
