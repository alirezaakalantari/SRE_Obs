# Stage 1 — build
FROM golang:1.22-alpine AS builder
WORKDIR /app
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o /api ./cmd/api

# Stage 2 — runtime
FROM alpine:3.19
RUN apk add --no-cache wget && addgroup -S app && adduser -S app -G app
COPY --from=builder /api /usr/local/bin/api
USER app
EXPOSE 8080 2112
ENTRYPOINT ["api"]
