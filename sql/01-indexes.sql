-- db-stress-suite: keys, foreign keys, CHECKs and FULLTEXT for MySQL 8.0/8.4
-- and Percona Server 8.4. Run after the bulk load (sql/load-data.sh does it).

USE stressdb;

-- Adding a foreign key with this off lets InnoDB build it in place instead of
-- copying the whole table, which matters at 20 million rows.
SET foreign_key_checks = 0;

ALTER TABLE t_tickets
  ADD KEY idx_status_priority_created (status, priority, created_at),
  ADD KEY idx_assignee_status (assignee_id, status),
  ADD KEY idx_created (created_at),
  ADD FULLTEXT KEY ft_subject_body (subject, body);

ALTER TABLE t_ticket_events
  ADD KEY idx_ticket_created (ticket_id, created_at),
  ADD CONSTRAINT fk_event_ticket FOREIGN KEY (ticket_id)
    REFERENCES t_tickets (id) ON DELETE CASCADE;

ALTER TABLE p_payments
  ADD UNIQUE KEY uk_idempotency (idempotency_key),
  ADD KEY idx_status_created (status, created_at),
  ADD KEY idx_account_created (account_id, created_at),
  ADD KEY idx_card_network (card_network),
  ADD KEY idx_created (created_at),
  ADD CONSTRAINT chk_amount_positive CHECK (amount > 0),
  ADD CONSTRAINT chk_payload_shape CHECK (JSON_VALID(payload));

ALTER TABLE p_ledger
  ADD KEY idx_payment (payment_id),
  ADD CONSTRAINT fk_ledger_payment FOREIGN KEY (payment_id)
    REFERENCES p_payments (id) ON DELETE CASCADE;

ALTER TABLE p_refunds
  ADD KEY idx_payment (payment_id),
  ADD CONSTRAINT fk_refund_payment FOREIGN KEY (payment_id)
    REFERENCES p_payments (id) ON DELETE CASCADE;

ALTER TABLE l_events
  ADD KEY idx_service_level_created (service, level, created_at),
  ADD KEY idx_created_at (created_at),
  ADD KEY idx_trace (trace_id);

ALTER TABLE d_date ADD KEY idx_year_month (year, month);
ALTER TABLE d_customer ADD KEY idx_segment (segment);
ALTER TABLE d_product ADD KEY idx_category (category);

ALTER TABLE f_sales
  ADD KEY idx_date (date_key),
  ADD KEY idx_customer (customer_key),
  ADD KEY idx_product (product_key);
