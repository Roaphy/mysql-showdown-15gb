-- db-stress-suite: schema for four load profiles on one MySQL 8.0 instance.
-- Run once: mysql -u root < sql/01-schema.sql
-- Every table is in the stressdb database so the suite never touches real data.

CREATE DATABASE IF NOT EXISTS stressdb
  DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
USE stressdb;

-- ---------------------------------------------------------------------------
-- 1. Ticketing system: tickets, agents, audit trail of ticket events.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS t_agents (
  id          INT UNSIGNED NOT NULL PRIMARY KEY,
  name        VARCHAR(64)  NOT NULL,
  team        ENUM('support','billing','platform') NOT NULL,
  created_at  DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS t_tickets (
  id            BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  subject       VARCHAR(200) NOT NULL,
  body          TEXT,
  status        ENUM('new','open','pending','closed') NOT NULL DEFAULT 'new',
  priority      TINYINT UNSIGNED NOT NULL DEFAULT 3,
  requester_id  INT UNSIGNED NOT NULL,
  assignee_id   INT UNSIGNED NULL,
  tags          JSON NULL,
  created_at    DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at    DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  closed_at     DATETIME NULL,
  KEY idx_status_priority_created (status, priority, created_at),
  KEY idx_assignee_status (assignee_id, status),
  KEY idx_created (created_at),
  FULLTEXT KEY ft_subject_body (subject, body)
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS t_ticket_events (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  ticket_id   BIGINT UNSIGNED NOT NULL,
  actor_id    INT UNSIGNED NOT NULL,
  kind        ENUM('comment','status','assign','sla') NOT NULL,
  body        VARCHAR(1000),
  created_at  DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  KEY idx_ticket_created (ticket_id, created_at),
  CONSTRAINT fk_event_ticket FOREIGN KEY (ticket_id)
    REFERENCES t_tickets (id) ON DELETE CASCADE
) ENGINE=InnoDB;

-- ---------------------------------------------------------------------------
-- 2. Payments: money as DECIMAL, request body as JSON, idempotency key,
--    ledger rows, refunds. JSON is stored in the native JSON type (binary,
--    validated) and read through a STORED generated column and a
--    multi-valued index, which is how real payment services query JSON.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS p_payments (
  id               BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  idempotency_key  CHAR(36) NOT NULL,
  account_id       INT UNSIGNED NOT NULL,
  amount           DECIMAL(18,4) NOT NULL,
  currency         CHAR(3) NOT NULL,
  status           ENUM('pending','authorized','captured','refunded','failed') NOT NULL DEFAULT 'pending',
  version          INT UNSIGNED NOT NULL DEFAULT 1,
  payload          JSON NOT NULL,
  card_network     VARCHAR(16)
                   GENERATED ALWAYS AS (payload->>'$.card.network') STORED,
  created_at       DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at       DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  UNIQUE KEY uk_idempotency (idempotency_key),
  KEY idx_status_created (status, created_at),
  KEY idx_account_created (account_id, created_at),
  KEY idx_card_network (card_network),
  KEY idx_created (created_at),
  CONSTRAINT chk_amount_positive CHECK (amount > 0),
  CONSTRAINT chk_payload_shape CHECK (
    JSON_SCHEMA_VALID('{"type":"object","required":["method","card"]}', payload)
  )
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS p_ledger (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  payment_id  BIGINT UNSIGNED NOT NULL,
  entry       ENUM('debit','credit') NOT NULL,
  amount      DECIMAL(18,4) NOT NULL,
  created_at  DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  KEY idx_payment (payment_id),
  CONSTRAINT fk_ledger_payment FOREIGN KEY (payment_id)
    REFERENCES p_payments (id) ON DELETE CASCADE
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS p_refunds (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  payment_id  BIGINT UNSIGNED NOT NULL,
  amount      DECIMAL(18,4) NOT NULL,
  reason      VARCHAR(120) NOT NULL,
  created_at  DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  KEY idx_payment (payment_id),
  CONSTRAINT fk_refund_payment FOREIGN KEY (payment_id)
    REFERENCES p_payments (id) ON DELETE CASCADE
) ENGINE=InnoDB;

-- Multi-valued index over payload->'$.tags' (MySQL 8.0.17+).
-- It lets "WHERE JSON_OVERLAPS(tags, ...)" or MEMBER OF use an index.
ALTER TABLE p_payments
  ADD KEY idx_payload_tags ((CAST(payload->'$.tags' AS CHAR(16) ARRAY)));

-- ---------------------------------------------------------------------------
-- 3. Application logs: append-only, high volume, range partitioned by day.
--    The primary key starts with id and includes the partition key.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS l_events (
  id          BIGINT UNSIGNED NOT NULL AUTO_INCREMENT,
  created_at  DATETIME(3) NOT NULL,
  level       ENUM('DEBUG','INFO','WARN','ERROR','FATAL') NOT NULL,
  service     VARCHAR(32) NOT NULL,
  trace_id    CHAR(32) NOT NULL,
  message     VARCHAR(512) NOT NULL,
  ctx         JSON NULL,
  PRIMARY KEY (id, created_at),
  KEY idx_service_level_created (service, level, created_at),
  KEY idx_created_at (created_at),
  KEY idx_trace (trace_id)
) ENGINE=InnoDB
PARTITION BY RANGE COLUMNS (created_at) (
  PARTITION p_2025      VALUES LESS THAN ('2026-01-01'),
  PARTITION p_2026_h1   VALUES LESS THAN ('2026-07-01'),
  PARTITION p_2026_h2   VALUES LESS THAN ('2027-01-01'),
  PARTITION p_future    VALUES LESS THAN (MAXVALUE)
);

-- ---------------------------------------------------------------------------
-- 4. Data warehouse: star schema plus a daily aggregate that is refreshed
--    with INSERT ... SELECT ... ON DUPLICATE KEY UPDATE.
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS d_date (
  date_key  INT UNSIGNED NOT NULL PRIMARY KEY,
  full_date DATE NOT NULL,
  year      SMALLINT UNSIGNED NOT NULL,
  quarter   TINYINT UNSIGNED NOT NULL,
  month     TINYINT UNSIGNED NOT NULL,
  day       TINYINT UNSIGNED NOT NULL,
  is_weekend TINYINT(1) NOT NULL,
  KEY idx_year_month (year, month)
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS d_customer (
  customer_key INT UNSIGNED NOT NULL PRIMARY KEY,
  name         VARCHAR(80) NOT NULL,
  segment      ENUM('retail','smb','enterprise') NOT NULL,
  country      CHAR(2) NOT NULL,
  signup_date  DATE NOT NULL,
  KEY idx_segment (segment)
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS d_product (
  product_key INT UNSIGNED NOT NULL PRIMARY KEY,
  sku         VARCHAR(24) NOT NULL,
  name        VARCHAR(80) NOT NULL,
  category    VARCHAR(32) NOT NULL,
  list_price  DECIMAL(12,2) NOT NULL,
  KEY idx_category (category)
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS d_channel (
  channel_key TINYINT UNSIGNED NOT NULL PRIMARY KEY,
  name        VARCHAR(24) NOT NULL
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS f_sales (
  id            BIGINT UNSIGNED NOT NULL AUTO_INCREMENT PRIMARY KEY,
  date_key      INT UNSIGNED NOT NULL,
  customer_key  INT UNSIGNED NOT NULL,
  product_key   INT UNSIGNED NOT NULL,
  channel_key   TINYINT UNSIGNED NOT NULL,
  qty           SMALLINT UNSIGNED NOT NULL,
  amount        DECIMAL(14,2) NOT NULL,
  discount      DECIMAL(14,2) NOT NULL DEFAULT 0,
  cost          DECIMAL(14,2) NOT NULL DEFAULT 0,
  created_at    DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  KEY idx_date (date_key),
  KEY idx_customer (customer_key),
  KEY idx_product (product_key)
) ENGINE=InnoDB;

CREATE TABLE IF NOT EXISTS f_sales_daily (
  date_key      INT UNSIGNED NOT NULL,
  customer_key  INT UNSIGNED NOT NULL,
  orders        INT UNSIGNED NOT NULL DEFAULT 0,
  revenue       DECIMAL(16,2) NOT NULL DEFAULT 0,
  updated_at    DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (date_key, customer_key)
) ENGINE=InnoDB;
