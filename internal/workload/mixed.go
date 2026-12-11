package workload

import (
	"context"
	"database/sql"
	"time"

	"github.com/Roaphy/mysql-showdown-15gb/internal/bench"
)

// mixed is the everyday production mix: writes, reads and one report.
func mixed() bench.Workload {
	return combine("mixed", map[*bench.Workload]int{
		ptr(ticketing()): 30,
		ptr(payments()):  30,
		ptr(logs()):      20,
		ptr(dwh()):       20,
	})
}

// analytics is one heavy warehouse report against a light stream of writes.
// It shows whether reporting starves the transactional path.
func analytics() bench.Workload {
	return combine("analytics", map[*bench.Workload]int{
		ptr(dwh()):     50,
		ptr(logs()):    20,
		ptr(payments()): 30,
	})
}

func ptr(w bench.Workload) *bench.Workload { return &w }

// combine merges workloads and scales each operation weight so the total of
// each source workload matches its share.
func combine(name string, parts map[*bench.Workload]int) bench.Workload {
	out := bench.Workload{Name: name}
	for w, share := range parts {
		sum := 0
		for _, op := range w.Ops {
			sum += op.Weight
		}
		for _, op := range w.Ops {
			weight := op.Weight * share / max(sum, 1)
			if weight < 1 {
				weight = 1
			}
			out.Ops = append(out.Ops, bench.Op{Name: op.Name, Weight: weight, Fn: op.Fn})
		}
	}
	return out
}

func max(a, b int) int {
	if a > b {
		return a
	}
	return b
}

// lockContention updates two rows in two orders, so concurrent workers
// deadlock on purpose. A deadlock (1213) is the expected answer here.
func lockContention() bench.Workload {
	return bench.Workload{
		Name: "deadlock",
		Ops: []bench.Op{
			{Name: "two_row_update_deadlock", Weight: 100, Fn: twoRowUpdate},
		},
	}
}

func twoRowUpdate(ctx context.Context, db *sql.DB) error {
	a, b := randInt(50), randInt(50)
	if a == b {
		b = a%50 + 1
	}
	if randInt(2) == 1 {
		a, b = b, a
	}
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()

	if _, err := tx.ExecContext(ctx,
		`UPDATE t_tickets SET priority = priority WHERE id = ?`, a); err != nil {
		if isDeadlock(err) {
			return nil
		}
		return err
	}
	time.Sleep(2 * time.Millisecond)
	if _, err := tx.ExecContext(ctx,
		`UPDATE t_tickets SET priority = priority WHERE id = ?`, b); err != nil {
		if isDeadlock(err) {
			return nil
		}
		return err
	}
	if err := tx.Commit(); err != nil {
		if isDeadlock(err) {
			return nil
		}
		return err
	}
	return nil
}
