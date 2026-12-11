// dbstress drives a MySQL 8.0 instance with realistic application load:
// ticketing, payments with JSON, application logs and a data warehouse.
//
//	go build -o dbstress ./cmd/dbstress
//	./dbstress -scenario mixed -workers 16 -duration 60s
package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"os/signal"
	"syscall"
	"text/tabwriter"
	"time"

	_ "github.com/go-sql-driver/mysql"

	"github.com/Roaphy/mysql-showdown-15gb/internal/bench"
	"github.com/Roaphy/mysql-showdown-15gb/internal/workload"
)

func main() {
	var (
		dsn      = flag.String("dsn", "root@tcp(127.0.0.1:3306)/stressdb?parseTime=true&loc=UTC", "MySQL DSN")
		scenario = flag.String("scenario", "mixed", "ticket, payment, log, dwh, mixed, deadlock, analytics or list")
		workers  = flag.Int("workers", 16, "number of concurrent workers")
		duration = flag.Duration("duration", 60*time.Second, "run time")
		think    = flag.Duration("think", 0, "maximum pause between operations of one worker")
		out      = flag.String("out", "", "write the result as JSON to this file")
		maxP99   = flag.Duration("max-p99", 0, "exit with code 1 when any p99 is above this")
		opTO     = flag.Duration("op-timeout", 2*time.Minute, "give up on one operation after this long")
	)
	flag.Parse()

	if *scenario == "list" {
		for _, n := range workload.Names() {
			fmt.Println(n)
		}
		return
	}

	work, err := workload.For(*scenario)
	if err != nil {
		fail(err)
	}

	db, err := sql.Open("mysql", *dsn)
	if err != nil {
		fail(err)
	}
	defer db.Close()
	db.SetMaxOpenConns(*workers + 4)
	db.SetMaxIdleConns(*workers + 4)
	db.SetConnMaxLifetime(5 * time.Minute)

	pingCtx, cancelPing := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancelPing()
	if err := db.PingContext(pingCtx); err != nil {
		fail(fmt.Errorf("cannot reach MySQL at %s: %w\ncreate the schema first: sql/01-schema.sql and sql/02-seed.sql", *dsn, err))
	}

	var version, dbname string
	if err := db.QueryRow("SELECT VERSION(), DATABASE()").Scan(&version, &dbname); err == nil {
		fmt.Printf("mysql %s   database %s\n", version, dbname)
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	runCtx, cancelRun := context.WithTimeout(ctx, *duration)
	defer cancelRun()

	fmt.Printf("scenario %s   workers %d   duration %s\n\n", work.Name, *workers, duration.Round(time.Second))

	runner := bench.Runner{Workers: *workers, Think: *think, OpTimeout: *opTO, Work: work}
	res := runner.Run(runCtx, db)
	printResult(res)

	if *out != "" {
		blob, err := json.MarshalIndent(res, "", "  ")
		if err != nil {
			fail(err)
		}
		if err := os.WriteFile(*out, append(blob, '\n'), 0o644); err != nil {
			fail(err)
		}
		fmt.Printf("\nwrote %s\n", *out)
	}

	if *maxP99 > 0 {
		for _, op := range res.Ops {
			if op.P99ms > float64(maxP99.Milliseconds()) {
				fmt.Fprintf(os.Stderr, "\nFAIL: %s p99 %.2f ms is above %s\n", op.Name, op.P99ms, *maxP99)
				os.Exit(1)
			}
		}
	}
}

func printResult(res bench.Result) {
	w := tabwriter.NewWriter(os.Stdout, 0, 4, 2, ' ', tabwriter.AlignRight)
	fmt.Fprintln(w, "operation\tcount\terrors\tops/s\tp50\tp95\tp99\tmax")
	for _, op := range res.Ops {
		fmt.Fprintf(w, "%s\t%d\t%d\t%.1f\t%.2fms\t%.2fms\t%.2fms\t%.2fms\n",
			op.Name, op.Count, op.Errors, op.OpsPerSec,
			op.P50ms, op.P95ms, op.P99ms, op.MaxMs)
	}
	w.Flush()
	fmt.Printf("\ntotal %d operations in %.1fs = %.1f ops/s, %d errors\n",
		res.TotalOps, res.DurationSec, res.OpsPerSec, res.TotalErrors)
	for msg, n := range res.ErrorSamples {
		fmt.Printf("  error x%d: %s\n", n, msg)
	}
}

func fail(err error) {
	fmt.Fprintln(os.Stderr, "dbstress:", err)
	os.Exit(2)
}
