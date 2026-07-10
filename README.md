# SRE Observability Stack

A production-grade observability stack built around a realistic Go HTTP service. It demonstrates the core competencies of a Site Reliability Engineer: service instrumentation, golden-signal monitoring, SLI/SLO definition, multi-window error-budget burn-rate alerting, and infrastructure-as-code discipline.

Everything comes up with one command and is live from the first second — a companion traffic generator continuously exercises the API so dashboards and alerts have data immediately.

```
            ┌──────────┐    HTTP     ┌─────────────────────┐
            │ loadgen  │ ─────────►  │  api-service :8080  │
            └──────────┘             │  /metrics    :2112  │
                                     └──────────┬──────────┘
                                                │ scrape
                                     ┌──────────▼──────────┐
                                     │   prometheus :9090  │
                                     └─────┬──────────┬────┘
                                           │          │
                              ┌────────────▼───┐  ┌───▼─────────────┐
                              │ alertmanager   │  │  grafana :3000  │
                              │     :9093      │  │  (provisioned)  │
                              └────────┬───────┘  └─────────────────┘
                                       │ webhook
                              ┌────────▼────────┐
                              │ webhook-logger  │
                              │     :5001       │
                              └─────────────────┘
```

## Stack

Go 1.22 · Docker Compose · Prometheus · Grafana · Alertmanager · Make

## Quickstart

```bash
make up        # build + start the full stack (~1 min)
```

| Service | URL | Notes |
|---|---|---|
| API | http://localhost:8080/books | Book Store domain |
| Metrics | http://localhost:2112/metrics | Prometheus exposition |
| Prometheus | http://localhost:9090 | Targets, rules, alerts |
| Grafana | http://localhost:3000 | anonymous access enabled (admin/admin) |
| Alertmanager | http://localhost:9093 | Alert routing & silences |

Grafana opens straight onto two provisioned dashboards (no manual setup):
**SRE Overview** (golden signals) and **Error Budget** (burn rate + SLO).

## Demo Script

```bash
make up         # steady ~30 RPS, ~1% errors — dashboards go live
make spike      # ramp to 10x traffic, hold, ramp down — watch latency
make chaos      # inject 5xx + malformed traffic — watch alerts fire
make status     # container health, Prometheus targets, active alerts
make calm       # recover; alerts resolve and webhook-logger logs the resolution
make down       # tear everything down including volumes
```

Run `make chaos`, then watch alerts move from pending → firing in Prometheus
(`/alerts`), get routed by Alertmanager, and land in the `webhook-logger` logs:

```bash
docker compose logs -f webhook-logger
```

## The Four Golden Signals

The metrics middleware wraps every handler, so instrumentation is automatic and a
new endpoint is monitored the moment it is added.

| Signal | Metric | Type |
|---|---|---|
| Latency | `http_request_duration_seconds` | Histogram (0.005–10s) |
| Traffic | `http_requests_total` | Counter (method, handler, status) |
| Errors | `http_requests_total{status=~"5.."}` | derived |
| Saturation | `go_goroutines`, `process_resident_memory_bytes`, `http_requests_in_flight` | Gauge |

Application metrics: `books_in_store`, `orders_processed_total`,
`order_processing_duration_seconds`.

## SLIs & SLOs

| SLO | SLI | Target | Window |
|---|---|---|---|
| Availability | `rate(http_requests_total{status!~"5.."}[28d]) / rate(http_requests_total[28d])` | 99.9% | 28d (43.2 min/mo budget) |
| Read latency | `histogram_quantile(0.95, …{handler="/books"})` | < 200 ms | rolling 5m |
| Write latency | `histogram_quantile(0.95, …{handler="/orders"})` | < 500 ms | rolling 5m |
| Order success | `rate(orders_processed_total{status="fulfilled"}[28d]) / rate(orders_processed_total[28d])` | 99.5% | 28d |

### Multi-window, multi-burn-rate alerts

Following the Google SRE workbook, error-budget alerts fire on the *rate* of budget
consumption rather than a raw threshold — earlier warning, fewer false pages.

| Alert | Condition | Severity | Budget impact |
|---|---|---|---|
| `ErrorBudgetBurnFast` | 14× burn over 1h **and** 5h | critical | gone in < 3 days |
| `ErrorBudgetBurnSlow` | 3× burn over 6h **and** 24h | warning | gone in < 2 weeks |

Plus availability (`HighErrorRate`, `CriticalErrorRate`, `ServiceDown`) and latency
(`HighP99Latency`, `CriticalP99Latency`) tiers.

## Layout

```
cmd/api/          Go HTTP service (Book Store domain)
cmd/loadgen/      configurable traffic generator (normal/spike/chaos/canary)
cmd/webhook/      tiny alert-receiver that pretty-prints payloads
internal/store/   in-memory store (sync.RWMutex), seeded with 20 books
internal/metrics/ Prometheus metric definitions
internal/middleware/ metrics + structured logging middleware
prometheus/       prometheus.yml + recording & alert rules
alertmanager/     routing config (two-route tree, inhibit rules)
grafana/          provisioned datasource + dashboards-as-code (JSON)
docker-compose.yml  full stack
Makefile          developer & demo interface
```

## Developer Workflow

```bash
make test    # go test -race ./...
make lint    # golangci-lint
make fmt     # go fmt + goimports
make prom-reload  # hot-reload Prometheus rules after editing them
```

## Design Notes (interview talking points)

- **Why histograms for latency?** Percentiles (p95/p99) are computed across
  aggregated buckets — a gauge only stores the latest value and cannot be
  re-aggregated after the fact.
- **Why recording rules?** Expensive percentile/ratio queries over long windows
  are pre-computed on a schedule so dashboards and alerts read cheap series.
- **Why a 28-day rolling window?** It is month-length independent and degrades in
  real time instead of resetting on a calendar boundary.
- **Why burn-rate alerts?** They are proportional to impact: a 14× burn is far more
  urgent than 1.1× at the same instantaneous error rate, and they page sooner.
- **Route-pattern labels** (`/books/{id}` not `/books/42`) keep metric cardinality
  bounded.
