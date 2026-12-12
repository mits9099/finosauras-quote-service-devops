package main

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/promauto"
	"github.com/prometheus/client_golang/prometheus/promhttp"
	"github.com/redis/go-redis/v9"
)

var (
	requests = promauto.NewCounterVec(prometheus.CounterOpts{
		Name: "http_requests_total",
		Help: "HTTP requests by route and status code.",
	}, []string{"route", "code"})
	latency = promauto.NewHistogramVec(prometheus.HistogramOpts{
		Name:    "http_request_duration_seconds",
		Help:    "HTTP request latency by route.",
		Buckets: prometheus.DefBuckets,
	}, []string{"route"})
)

type statusRecorder struct {
	http.ResponseWriter
	code int
}

func (r *statusRecorder) WriteHeader(code int) {
	r.code = code
	r.ResponseWriter.WriteHeader(code)
}

func instrument(route, version string, h http.HandlerFunc) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		w.Header().Set("X-App-Version", version)
		rec := &statusRecorder{ResponseWriter: w, code: http.StatusOK}
		h(rec, r)
		requests.WithLabelValues(route, strconv.Itoa(rec.code)).Inc()
		latency.WithLabelValues(route).Observe(time.Since(start).Seconds())
	}
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}

func env(key, def string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return def
}

func main() {
	log := slog.New(slog.NewJSONHandler(os.Stdout, nil))
	version := env("APP_VERSION", "dev")
	badRelease := os.Getenv("BAD_RELEASE")
	log = log.With("service", "quote", "version", version)

	if os.Getenv("BROKER_API_KEY") == "" {
		log.Error("BROKER_API_KEY is not set, refusing to start")
		os.Exit(1)
	}

	if badRelease == "crash" {
		log.Error("BAD_RELEASE=crash, exiting during startup")
		time.Sleep(3 * time.Second)
		os.Exit(1)
	}

	rdb := redis.NewClient(&redis.Options{Addr: env("REDIS_ADDR", "localhost:6379")})
	defer rdb.Close()

	mux := http.NewServeMux()

	mux.HandleFunc("GET /healthz", instrument("/healthz", version, func(w http.ResponseWriter, _ *http.Request) {
		writeJSON(w, http.StatusOK, map[string]string{"status": "ok"})
	}))

	mux.HandleFunc("GET /depz", instrument("/depz", version, func(w http.ResponseWriter, r *http.Request) {
		ctx, cancel := context.WithTimeout(r.Context(), 500*time.Millisecond)
		defer cancel()
		if err := rdb.Ping(ctx).Err(); err != nil {
			writeJSON(w, http.StatusServiceUnavailable, map[string]string{"redis": err.Error()})
			return
		}
		writeJSON(w, http.StatusOK, map[string]string{"redis": "ok"})
	}))

	mux.HandleFunc("GET /quote/{symbol}", instrument("/quote", version, func(w http.ResponseWriter, r *http.Request) {
		if badRelease == "500" {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "BAD_RELEASE=500"})
			return
		}
		symbol := strings.ToUpper(r.PathValue("symbol"))
		ctx, cancel := context.WithTimeout(r.Context(), 300*time.Millisecond)
		defer cancel()
		raw, err := rdb.Get(ctx, "price:"+symbol).Result()
		switch {
		case errors.Is(err, redis.Nil):
			writeJSON(w, http.StatusNotFound, map[string]string{"error": "unknown symbol"})
			return
		case err != nil:
			log.Warn("redis read failed", "symbol", symbol, "err", err)
			writeJSON(w, http.StatusServiceUnavailable, map[string]string{"error": "price store unavailable"})
			return
		}
		var tick struct {
			Price string `json:"price"`
			TS    int64  `json:"ts"`
		}
		if err := json.Unmarshal([]byte(raw), &tick); err != nil {
			writeJSON(w, http.StatusInternalServerError, map[string]string{"error": "bad price record"})
			return
		}
		writeJSON(w, http.StatusOK, map[string]any{"symbol": symbol, "price": tick.Price, "ts": tick.TS, "version": version})
	}))

	mux.Handle("GET /metrics", promhttp.Handler())

	shutdownTimeout, err := time.ParseDuration(env("SHUTDOWN_TIMEOUT", "20s"))
	if err != nil {
		log.Error("invalid SHUTDOWN_TIMEOUT", "err", err)
		os.Exit(1)
	}

	srv := &http.Server{
		Addr:              ":" + env("PORT", "8080"),
		Handler:           mux,
		ReadHeaderTimeout: 5 * time.Second,
	}

	go func() {
		log.Info("listening", "addr", srv.Addr)
		if err := srv.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Error("server failed", "err", err)
			os.Exit(1)
		}
	}()

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()
	<-ctx.Done()

	// Stops accepting new connections immediately; draining traffic away first is the platform's job.
	log.Info("shutdown signal received, draining in-flight requests", "timeout", shutdownTimeout.String())
	sctx, cancel := context.WithTimeout(context.Background(), shutdownTimeout)
	defer cancel()
	if err := srv.Shutdown(sctx); err != nil {
		log.Error("graceful shutdown failed", "err", err)
		os.Exit(1)
	}
	log.Info("stopped")
}
