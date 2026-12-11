package workload

import (
	"context"
	"database/sql"
	"fmt"

	"github.com/Roaphy/mysql-showdown-15gb/internal/bench"
)

func payments() bench.Workload {
	return bench.Workload{
		Name: "payments",
		Ops: []bench.Op{
			{Name: "payment_create_with_json", Weight: 25, Fn: createPayment},
			{Name: "payment_json_lookup_indexed", Weight: 20, Fn: paymentJSONLookup},
			{Name: "payment_json_path_scan", Weight: 10, Fn: paymentJSONScan},
			{Name: "payment_idempotent_replay", Weight: 10, Fn: idempotentReplay},
			{Name: "payment_refund_tx", Weight: 15, Fn: refundPayment},
			{Name: "payment_settlement_report", Weight: 10, Fn: settlementReport},
			{Name: "payment_json_table_splits", Weight: 10, Fn: splitReport},
		},
	}
}

// paymentPayload is the JSON body a payment API stores: nested objects, an
// array of splits, tags and metadata.
func paymentPayload(network, currency string, attempt int) string {
	return fmt.Sprintf(`{"method":"card","card":{"network":%q,"last4":"4242","auth":{"cvv_checked":true,"3ds":"y"}},"splits":[{"currency":%q,"amount":12.50},{"currency":"USD","amount":3.25}],"tags":["eu","retry"],"metadata":{"ip":"10.0.0.%d","attempt":%d}}`,
		network, currency, randInt(250), attempt)
}

// createPayment: authorise and book the money in one transaction.
func createPayment(ctx context.Context, db *sql.DB) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()

	amount := float64(randInt(500000)) / 100
	res, err := tx.ExecContext(ctx,
		`INSERT INTO p_payments (idempotency_key, account_id, amount, currency, status, payload)
		 VALUES (UUID(), ?, ?, ?, 'pending', ?)`,
		randInt(100000), amount, pick("EUR", "USD", "GBP"),
		paymentPayload(pick("visa", "mastercard", "amex"), "EUR", randInt(3)))
	if err != nil {
		return err
	}
	id, err := res.LastInsertId()
	if err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx,
		`INSERT INTO p_ledger (payment_id, entry, amount) VALUES (?, 'debit', ?)`,
		id, amount); err != nil {
		return err
	}
	return tx.Commit()
}

// paymentJSONLookup: query a JSON field through the STORED generated column,
// which is indexed. This is the fast way to filter on JSON.
func paymentJSONLookup(ctx context.Context, db *sql.DB) error {
	rows, err := db.QueryContext(ctx,
		`SELECT id, amount, status
		   FROM p_payments
		  WHERE card_network = ? AND status = ?
		  ORDER BY created_at DESC
		  LIMIT 20`, pick("visa", "mastercard", "amex"), pick("captured", "refunded"))
	if err != nil {
		return err
	}
	_, err = drain(rows)
	return err
}

// paymentJSONScan: filter on a JSON path with no index. It reads the whole
// table, which is what an unindexed JSON query costs.
func paymentJSONScan(ctx context.Context, db *sql.DB) error {
	var n int
	return db.QueryRowContext(ctx,
		`SELECT COUNT(*)
		   FROM p_payments
		  WHERE JSON_UNQUOTE(JSON_EXTRACT(payload, '$.metadata.attempt')) > 1
		    AND JSON_UNQUOTE(JSON_EXTRACT(payload, '$.method')) = 'card'`).Scan(&n)
}

// idempotentReplay: the same key twice. The second insert must fail with 1062,
// and the client treats that as success.
func idempotentReplay(ctx context.Context, db *sql.DB) error {
	key := "stress-suite-idempotency-key"
	_, err := db.ExecContext(ctx,
		`INSERT INTO p_payments (idempotency_key, account_id, amount, currency, status, payload)
		 VALUES (?, ?, 19.99, 'EUR', 'pending', ?)`,
		key, randInt(100000), paymentPayload("visa", "EUR", 1))
	if err != nil && !isDuplicate(err) {
		return err
	}
	return nil
}

// refundPayment: read the row FOR UPDATE, write the refund, move the money
// back in the ledger, bump the version.
func refundPayment(ctx context.Context, db *sql.DB) error {
	tx, err := db.BeginTx(ctx, nil)
	if err != nil {
		return err
	}
	defer tx.Rollback()

	id := randInt(paymentRows)
	var amount float64
	var status string
	err = tx.QueryRowContext(ctx,
		`SELECT amount, status FROM p_payments WHERE id = ? FOR UPDATE`, id).Scan(&amount, &status)
	if err == sql.ErrNoRows {
		return nil
	}
	if err != nil {
		return err
	}
	if status != "captured" {
		return tx.Rollback()
	}
	half := amount / 2
	if _, err := tx.ExecContext(ctx,
		`INSERT INTO p_refunds (payment_id, amount, reason) VALUES (?, ?, 'customer request')`,
		id, half); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx,
		`UPDATE p_payments SET status = 'refunded', version = version + 1 WHERE id = ?`, id); err != nil {
		return err
	}
	if _, err := tx.ExecContext(ctx,
		`INSERT INTO p_ledger (payment_id, entry, amount) VALUES (?, 'credit', ?)`, id, half); err != nil {
		return err
	}
	return tx.Commit()
}

// settlementReport: daily totals per currency, the finance report.
func settlementReport(ctx context.Context, db *sql.DB) error {
	rows, err := db.QueryContext(ctx,
		`SELECT currency, DATE(created_at) AS day, COUNT(*) AS payments, SUM(amount) AS total
		   FROM p_payments
		  WHERE created_at >= NOW() - INTERVAL 30 DAY
		  GROUP BY currency, DATE(created_at)
		  ORDER BY day DESC, total DESC
		  LIMIT 100`)
	if err != nil {
		return err
	}
	_, err = drain(rows)
	return err
}

// splitReport: JSON_TABLE on the splits array, the way a multi-currency
// payment is broken into legs.
func splitReport(ctx context.Context, db *sql.DB) error {
	rows, err := db.QueryContext(ctx,
		`SELECT jt.currency, SUM(jt.amount) AS total
		   FROM p_payments p,
		        JSON_TABLE(p.payload, '$.splits[*]' COLUMNS (
		          currency CHAR(3) PATH '$.currency',
		          amount   DECIMAL(18,4) PATH '$.amount')) AS jt
		  WHERE p.created_at >= NOW() - INTERVAL 7 DAY
		  GROUP BY jt.currency`)
	if err != nil {
		return err
	}
	_, err = drain(rows)
	return err
}
