package workload

import (
	"context"
	"database/sql"
	"strings"

	"github.com/Roaphy/mysql-showdown-15gb/internal/bench"
)

func dwh() bench.Workload {
	return bench.Workload{
		Name: "dwh",
		Ops: []bench.Op{
			{Name: "dwh_bulk_load_200", Weight: 25, Fn: bulkLoad},
			{Name: "dwh_star_join_report", Weight: 25, Fn: starReport},
			{Name: "dwh_rollup_report", Weight: 15, Fn: rollupReport},
			{Name: "dwh_window_ranking", Weight: 15, Fn: windowRanking},
			{Name: "dwh_aggregate_refresh", Weight: 20, Fn: aggregateRefresh},
		},
	}
}

// bulkLoad inserts 200 fact rows in one statement, the extract-load step.
func bulkLoad(ctx context.Context, db *sql.DB) error {
	const batch = 200
	var sb strings.Builder
	sb.WriteString(`INSERT INTO f_sales (date_key, customer_key, product_key, channel_key, qty, amount, discount, cost) VALUES `)
	args := make([]any, 0, batch*8)
	for i := 0; i < batch; i++ {
		if i > 0 {
			sb.WriteString(",")
		}
		sb.WriteString("(?, ?, ?, ?, ?, ?, ?, ?)")
		args = append(args,
			20260101+randInt(1095)%365,
			randInt(customerRows), randInt(productRows), randInt(8),
			randInt(5),
			float64(randInt(200000))/100,
			float64(randInt(2000))/100,
			float64(randInt(150000))/100,
		)
	}
	return execRetry(ctx, db, sb.String(), args...)
}

// starReport joins the fact table to three dimensions and groups, which is
// the query a BI tool sends.
func starReport(ctx context.Context, db *sql.DB) error {
	rows, err := db.QueryContext(ctx,
		`SELECT dd.year, dc.segment, dp.category,
		        SUM(f.amount - f.discount) AS revenue, COUNT(*) AS orders
		   FROM f_sales f
		   JOIN d_date dd     ON dd.date_key = f.date_key
		   JOIN d_customer dc ON dc.customer_key = f.customer_key
		   JOIN d_product dp  ON dp.product_key = f.product_key
		  WHERE dd.year = 2026 AND dc.segment = ?
		  GROUP BY dd.year, dc.segment, dp.category
		  ORDER BY revenue DESC
		  LIMIT 20`, pick("retail", "smb", "enterprise"))
	if err != nil {
		return err
	}
	_, err = drain(rows)
	return err
}

// rollupReport adds subtotals per segment, a heavier plan than the plain group by.
func rollupReport(ctx context.Context, db *sql.DB) error {
	rows, err := db.QueryContext(ctx,
		`SELECT dc.segment, dp.category, SUM(f.amount) AS revenue
		   FROM f_sales f
		   JOIN d_customer dc ON dc.customer_key = f.customer_key
		   JOIN d_product dp  ON dp.product_key = f.product_key
		  WHERE f.date_key >= 20260101
		  GROUP BY dc.segment, dp.category WITH ROLLUP`)
	if err != nil {
		return err
	}
	_, err = drain(rows)
	return err
}

// windowRanking ranks products inside each category by revenue.
func windowRanking(ctx context.Context, db *sql.DB) error {
	rows, err := db.QueryContext(ctx,
		`SELECT category, product_key, revenue, rnk FROM (
		   SELECT dp.category, f.product_key, SUM(f.amount) AS revenue,
		          RANK() OVER (PARTITION BY dp.category ORDER BY SUM(f.amount) DESC) AS rnk
		     FROM f_sales f
		     JOIN d_product dp ON dp.product_key = f.product_key
		    WHERE f.date_key >= 20260101
		    GROUP BY dp.category, f.product_key
		 ) t
		 ORDER BY category, rnk
		 LIMIT 50`)
	if err != nil {
		return err
	}
	_, err = drain(rows)
	return err
}

// aggregateRefresh rebuilds a slice of the daily table from the fact table,
// the classic nightly job that competes with reports.
func aggregateRefresh(ctx context.Context, db *sql.DB) error {
	from := 20260101 + randInt(300)
	to := from + 7
	return execRetry(ctx, db,
		`INSERT INTO f_sales_daily (date_key, customer_key, orders, revenue)
		 SELECT f.date_key, f.customer_key, COUNT(*), SUM(f.amount - f.discount)
		   FROM f_sales f
		  WHERE f.date_key BETWEEN ? AND ?
		  GROUP BY f.date_key, f.customer_key
		 ON DUPLICATE KEY UPDATE
		    orders = VALUES(orders), revenue = VALUES(revenue)`, from, to)
}
