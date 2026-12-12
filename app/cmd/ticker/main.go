package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"math/rand/v2"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/redis/go-redis/v9"
)

var symbols = map[string]float64{
	"TCS":      4100,
	"INFY":     1500,
	"RELIANCE": 2900,
	"HDFCBANK": 1650,
	"SBIN":     820,
}

func main() {
	log := slog.New(slog.NewJSONHandler(os.Stdout, nil)).With("service", "ticker")
	addr := os.Getenv("REDIS_ADDR")
	if addr == "" {
		addr = "localhost:6379"
	}
	rdb := redis.NewClient(&redis.Options{Addr: addr})
	defer rdb.Close()

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM, syscall.SIGINT)
	defer stop()

	t := time.NewTicker(time.Second)
	defer t.Stop()
	log.Info("started", "redis", addr)

	for {
		select {
		case <-ctx.Done():
			log.Info("stopped")
			return
		case now := <-t.C:
			pipe := rdb.Pipeline()
			for sym, px := range symbols {
				px *= 1 + (rand.Float64()-0.5)*0.002
				symbols[sym] = px
				rec, _ := json.Marshal(map[string]any{"price": fmt.Sprintf("%.2f", px), "ts": now.Unix()})
				pipe.Set(ctx, "price:"+sym, rec, 0)
			}
			wctx, cancel := context.WithTimeout(ctx, 500*time.Millisecond)
			if _, err := pipe.Exec(wctx); err != nil {
				log.Warn("redis write failed", "err", err)
			}
			cancel()
		}
	}
}
