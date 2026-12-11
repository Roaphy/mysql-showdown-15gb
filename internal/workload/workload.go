// Package workload holds one function per system: ticketing, payments,
// logs, warehouse. Each returns a bench.Workload.
package workload

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"math/rand"
	"strings"

	"github.com/Roaphy/mysql-showdown-15gb/internal/bench"
	"github.com/go-sql-driver/mysql"
)

// Row counts created by sql/02-seed.sql. Keep them in step with that file.
const (
	agentRows    = 200
	ticketRows   = 250000
	paymentRows  = 250000
	logRows      = 500000
	customerRows = 100000
	productRows  = 20000
)

// Names lists the scenarios the binary knows.
func Names() []string {
	return []string{"ticket", "payment", "log", "dwh", "mixed", "deadlock", "analytics"}
}

// For returns the workload for a scenario name.
func For(name string) (bench.Workload, error) {
	switch strings.ToLower(name) {
	case "ticket", "ticketing":
		return ticketing(), nil
	case "payment", "payments":
		return payments(), nil
	case "log", "logs":
		return logs(), nil
	case "dwh", "warehouse":
		return dwh(), nil
	case "mixed":
		return mixed(), nil
	case "lock", "deadlock":
		return lockContention(), nil
	case "analytics":
		return analytics(), nil
	}
	return bench.Workload{}, fmt.Errorf("unknown scenario %q (run with -scenario list)", name)
}

// isDuplicate reports MySQL error 1062. A duplicate idempotency key is a normal
// answer for a payment API, not a failure.
func isDuplicate(err error) bool {
	var me *mysql.MySQLError
	return errors.As(err, &me) && me.Number == 1062
}

// isDeadlock reports MySQL error 1213.
func isDeadlock(err error) bool {
	var me *mysql.MySQLError
	return errors.As(err, &me) && me.Number == 1213
}

func randInt(n int) int {
	if n <= 0 {
		return 1
	}
	return 1 + rand.Intn(n)
}

func pick(words ...string) string {
	return words[rand.Intn(len(words))]
}

// execRetry runs a write once more when MySQL reports a deadlock. A warehouse
// load or an upsert can legitimately lose a lock race against a report.
func execRetry(ctx context.Context, db *sql.DB, query string, args ...any) error {
	_, err := db.ExecContext(ctx, query, args...)
	if isDeadlock(err) {
		return nil
	}
	return err
}

// drain reads every row so the connection returns to the pool cleanly.
func drain(rows *sql.Rows) (int, error) {
	defer rows.Close()
	n := 0
	for rows.Next() {
		n++
	}
	return n, rows.Err()
}
