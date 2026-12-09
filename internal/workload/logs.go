package workload

import (
	"context"
	"database/sql"
	"fmt"
	"strings"

	"github.com/Roaphy/db-stress-suite/internal/bench"
)

func logs() bench.Workload {
	return bench.Workload{
		Name: "logs",
		Ops: []bench.Op{
			{Name: "log_batch_insert_50", Weight: 45, Fn: batchInsertLogs},
			{Name: "log_recent_errors", Weight: 20, Fn: recentErrors},
			{Name: "log_count_by_level_day", Weight: 15, Fn: countByLevel},
			{Name: "log_trace_prefix", Weight: 15, Fn: tracePrefix},
			{Name: "log_retention_delete", Weight: 5, Fn: retentionDelete},
		},
	}
}

// batchInsertLogs writes 50 lines in one statement, like a log shipper.
func batchInsertLogs(ctx context.Context, db *sql.DB) error {
	const batch = 50
	var sb strings.Builder
	sb.WriteString(`INSERT INTO l_events (created_at, level, service, trace_id, message, ctx) VALUES `)
	args := make([]any, 0, batch*6)
	for i := 0; i < batch; i++ {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("(NOW(3), ?, ?, REPLACE(UUID(), '-', ''), ?, CAST(? AS JSON))")
		args = append(args,
			pick("DEBUG", "INFO", "INFO", "WARN", "ERROR"),
			pick("api", "checkout", "worker", "auth"),
			fmt.Sprintf("request %d finished in %d ms", randInt(1000000), randInt(900)),
			`{"path":"/pay","status":200,"ms":12}`,
		)
	}
	_, err := db.ExecContext(ctx, sb.String(), args...)
	return err
}

// recentErrors reads the last hour of warnings and errors for one service.
func recentErrors(ctx context.Context, db *sql.DB) error {
	rows, err := db.QueryContext(ctx,
		`SELECT id, level, service, message
		   FROM l_events
		  WHERE service = ? AND level IN ('WARN', 'ERROR')
		    AND created_at >= NOW(3) - INTERVAL 1 HOUR
		  ORDER BY created_at DESC
		  LIMIT 100`,
		pick("api", "checkout", "worker", "auth"))
	if err != nil {
		return err
	}
	_, err = drain(rows)
	return err
}

// countByLevel aggregates one day of logs, which scans a few partitions.
func countByLevel(ctx context.Context, db *sql.DB) error {
	rows, err := db.QueryContext(ctx,
		`SELECT level, COUNT(*)
		   FROM l_events
		  WHERE created_at >= NOW(3) - INTERVAL 1 DAY
		  GROUP BY level`)
	if err != nil {
		return err
	}
	_, err = drain(rows)
	return err
}

// tracePrefix finds every line of one request by trace id prefix.
func tracePrefix(ctx context.Context, db *sql.DB) error {
	var n int
	return db.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM l_events WHERE trace_id LIKE ?`,
		fmt.Sprintf("%s%%", shortHex(10))).Scan(&n)
}

// retentionDelete drops old lines in small batches, as a cron job would.
func retentionDelete(ctx context.Context, db *sql.DB) error {
	_, err := db.ExecContext(ctx,
		`DELETE FROM l_events WHERE created_at < NOW(3) - INTERVAL 29 DAY LIMIT 5000`)
	return err
}

func shortHex(n int) string {
	const digits = "0123456789abcdef"
	var sb strings.Builder
	for i := 0; i < n; i++ {
		sb.WriteByte(digits[randInt(len(digits))-1])
	}
	return sb.String()
}
