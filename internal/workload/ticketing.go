package workload

import (
	"context"
	"database/sql"
	"fmt"

	"github.com/Roaphy/mysql-showdown-15gb/internal/bench"
)

func ticketing() bench.Workload {
	return bench.Workload{
		Name: "ticketing",
		Ops: []bench.Op{
			{Name: "ticket_open", Weight: 20, Fn: openTicket},
			{Name: "ticket_list_agent_queue", Weight: 30, Fn: listTickets},
			{Name: "ticket_comment", Weight: 25, Fn: commentTicket},
			{Name: "ticket_close", Weight: 10, Fn: closeTicket},
			{Name: "ticket_fulltext_search", Weight: 10, Fn: searchTickets},
			{Name: "ticket_sla_report", Weight: 5, Fn: slaReport},
		},
	}
}

// openTicket: insert the ticket and its first event in one transaction, the
// write path of a help desk.
func openTicket(ctx context.Context, db *sql.DB) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()

	res, err := tx.ExecContext(ctx,
		// No CAST to JSON here: MariaDB has no JSON type and rejects that syntax
		// with error 1064. MySQL and Percona accept the same JSON text as a
		// plain string argument and validate it on insert.
		`INSERT INTO t_tickets (subject, body, status, priority, requester_id, assignee_id, tags)
		 VALUES (?, ?, 'new', ?, ?, ?, ?)`,
		fmt.Sprintf("%s issue %d", pick("Login", "Billing", "Export", "API", "Refund"), randInt(1000000)),
		"created by db-stress-suite",
		randInt(4), randInt(100000), randInt(agentRows),
		`{"source":"stress","tags":["eu","load"]}`)
	if err != nil {
		return err
	}
	id, err := res.LastInsertId()
	if err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx,
		`INSERT INTO t_ticket_events (ticket_id, actor_id, kind, body) VALUES (?, ?, 'status', 'opened')`,
		id, randInt(agentRows)); err != nil {
		return err
	}
	return tx.Commit()
}

// listTickets: the agent queue, an index range scan plus sort plus LIMIT.
func listTickets(ctx context.Context, db *sql.DB) error {
	rows, err := db.QueryContext(ctx,
		`SELECT id, subject, priority, created_at
		   FROM t_tickets
		  WHERE status = 'open' AND assignee_id = ?
		  ORDER BY priority DESC, created_at DESC
		  LIMIT 25`, randInt(agentRows))
	if err != nil {
		return err
	}
	_, err = drain(rows)
	return err
}

// commentTicket: append to the audit trail and touch the parent row, which
// takes a row lock on a hot ticket.
func commentTicket(ctx context.Context, db *sql.DB) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()

	if _, err := tx.ExecContext(ctx,
		`INSERT INTO t_ticket_events (ticket_id, actor_id, kind, body) VALUES (?, ?, 'comment', ?)`,
		randInt(ticketRows), randInt(agentRows), "customer replied, see thread"); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx,
		`UPDATE t_tickets SET updated_at = NOW() WHERE id = ?`, randInt(ticketRows)); err != nil {
		return err
	}
	return tx.Commit()
}

// closeTicket: status change with a guard so a closed ticket is not closed twice.
func closeTicket(ctx context.Context, db *sql.DB) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()

	id := randInt(ticketRows)
	if _, err := tx.ExecContext(ctx,
		`UPDATE t_tickets SET status = 'closed', closed_at = NOW() WHERE id = ? AND status <> 'closed'`,
		id); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx,
		`INSERT INTO t_ticket_events (ticket_id, actor_id, kind, body) VALUES (?, ?, 'status', 'closed')`,
		id, randInt(agentRows)); err != nil {
		return err
	}
	return tx.Commit()
}

// searchTickets: full text search, the query that hurts without a FULLTEXT index.
func searchTickets(ctx context.Context, db *sql.DB) error {
	var n int
	return db.QueryRowContext(ctx,
		`SELECT COUNT(*) FROM t_tickets
		  WHERE MATCH(subject, body) AGAINST (? IN BOOLEAN MODE)`,
		pick("Login", "Billing", "Export", "Refund")).Scan(&n)
}

// slaReport: aggregate over the last 30 days per agent, a report a support
// manager runs while tickets keep arriving.
func slaReport(ctx context.Context, db *sql.DB) error {
	rows, err := db.QueryContext(ctx,
		`SELECT assignee_id,
		        COUNT(*) AS tickets,
		        AVG(TIMESTAMPDIFF(MINUTE, created_at, COALESCE(closed_at, NOW()))) AS avg_minutes
		   FROM t_tickets
		  WHERE created_at >= NOW() - INTERVAL 30 DAY
		  GROUP BY assignee_id
		  ORDER BY tickets DESC
		  LIMIT 20`)
	if err != nil {
		return err
	}
	_, err = drain(rows)
	return err
}
