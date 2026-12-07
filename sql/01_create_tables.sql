-- =============================================================================
-- 01_create_tables.sql
--
-- Purpose  : Create the analysis tables, load the cleaned Fact_Sales export and
--            the Power BI reference exports, then run post-load checks.
-- Input    : data/powerbi_export/*.csv  (exported with DAX Studio, see
--            sql/reference/powerbi_reference_queries.dax)
-- Output   : retail.fact_sales            cleaned transactions (analysis input)
--            pbi_reference.*              Power BI results (validation only)
-- Run      : docker compose exec postgres sh -c
--              'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f /sql/01_create_tables.sql'
-- Re-run   : Safe. Tables are created only if missing; every load truncates
--            and reloads inside ONE transaction, so rows are never duplicated
--            and a failed load leaves the previous data untouched.
--            If a table definition changes, reset with: docker compose down -v
-- Scope    : No data cleaning is performed here. Cleaning is done upstream in
--            Power Query; the checks below only confirm the export is complete
--            and that the documented cleaning rules still hold.
-- =============================================================================

\set ON_ERROR_STOP on

CREATE SCHEMA IF NOT EXISTS retail;          -- analysis data and views
CREATE SCHEMA IF NOT EXISTS pbi_reference;   -- Power BI outputs, used only by validation

-- -----------------------------------------------------------------------------
-- 1. Tables
-- -----------------------------------------------------------------------------

-- Grain: one row per retained invoice product line (same as Power BI Fact_Sales).
-- Column mapping (Power BI -> PostgreSQL): Invoice -> invoice, StockCode -> stock_code,
-- Description -> description, Quantity -> quantity, InvoiceDate -> invoice_date,
-- Price -> price, CustomerID -> customer_id, Country -> country,
-- InvoiceDay -> invoice_day, Revenue -> revenue.
-- Fixed decimal (Currency, 4 dp) maps to NUMERIC(19,4): exact, no float rounding.
CREATE TABLE IF NOT EXISTS retail.fact_sales (
    invoice      TEXT          NOT NULL,   -- invoice number (identifier, kept as text)
    stock_code   TEXT          NOT NULL,   -- product code
    description  TEXT,                     -- product description
    quantity     INTEGER       NOT NULL,   -- units sold (> 0 and < 50,000 after cleaning)
    invoice_date TIMESTAMP     NOT NULL,   -- invoice date and time
    price        NUMERIC(19,4) NOT NULL,   -- unit price, GBP
    customer_id  TEXT          NOT NULL,   -- customer identifier (text, as in Power BI)
    country      TEXT,                     -- customer country
    invoice_day  DATE          NOT NULL,   -- invoice date without time
    revenue      NUMERIC(19,4) NOT NULL    -- quantity x price, GBP
);

CREATE TABLE IF NOT EXISTS pbi_reference.kpi (
    kpi_name  TEXT PRIMARY KEY,
    kpi_value NUMERIC NOT NULL
);

CREATE TABLE IF NOT EXISTS pbi_reference.customer_rfm (
    customer_id         TEXT PRIMARY KEY,
    first_purchase_date DATE          NOT NULL,
    last_purchase_date  DATE          NOT NULL,
    recency             INTEGER       NOT NULL,
    frequency           INTEGER       NOT NULL,
    monetary            NUMERIC(19,4) NOT NULL,
    r_score             SMALLINT      NOT NULL,
    f_score             SMALLINT      NOT NULL,
    m_score             SMALLINT      NOT NULL,
    segment             TEXT          NOT NULL,
    cohort_month        TEXT          NOT NULL
);

CREATE TABLE IF NOT EXISTS pbi_reference.segment_summary (
    segment            TEXT PRIMARY KEY,
    customers          INTEGER NOT NULL,
    customer_share     NUMERIC NOT NULL,
    revenue            NUMERIC NOT NULL,
    revenue_share      NUMERIC NOT NULL,
    avg_recency        NUMERIC NOT NULL,
    avg_frequency      NUMERIC NOT NULL,
    avg_monetary       NUMERIC NOT NULL,
    high_value_at_risk INTEGER NOT NULL
);

-- NULL = cell not yet fully observable (BLANK in Power BI); 0 = observed, nobody returned.
CREATE TABLE IF NOT EXISTS pbi_reference.cohort_cells (
    cohort_month       TEXT    NOT NULL,
    month_offset       INTEGER NOT NULL,
    eligible_customers INTEGER,
    active_customers   INTEGER,
    retention_rate     NUMERIC,
    PRIMARY KEY (cohort_month, month_offset)
);

CREATE TABLE IF NOT EXISTS pbi_reference.weighted_retention (
    month_offset         INTEGER PRIMARY KEY,
    eligible_all         INTEGER,
    active_all           INTEGER,
    retention_all        NUMERIC,
    eligible_excl_first  INTEGER,
    active_excl_first    INTEGER,
    retention_excl_first NUMERIC
);

-- -----------------------------------------------------------------------------
-- 2. Load (truncate + reload in a single transaction)
--    \copy reads the files on the psql side (inside the container: /data).
--    HEADER true skips the header line; FORCE_NULL turns empty values,
--    quoted or not, into NULL.
-- -----------------------------------------------------------------------------
BEGIN;

TRUNCATE TABLE
    retail.fact_sales,
    pbi_reference.kpi,
    pbi_reference.customer_rfm,
    pbi_reference.segment_summary,
    pbi_reference.cohort_cells,
    pbi_reference.weighted_retention;

\copy retail.fact_sales (invoice, stock_code, description, quantity, invoice_date, price, customer_id, country, invoice_day, revenue) FROM '/data/powerbi_export/fact_sales.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8', FORCE_NULL (description, country))
\copy pbi_reference.kpi (kpi_name, kpi_value) FROM '/data/powerbi_export/kpi_reference.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
\copy pbi_reference.customer_rfm (customer_id, first_purchase_date, last_purchase_date, recency, frequency, monetary, r_score, f_score, m_score, segment, cohort_month) FROM '/data/powerbi_export/customer_rfm.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
\copy pbi_reference.segment_summary (segment, customers, customer_share, revenue, revenue_share, avg_recency, avg_frequency, avg_monetary, high_value_at_risk) FROM '/data/powerbi_export/segment_summary.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8')
\copy pbi_reference.cohort_cells (cohort_month, month_offset, eligible_customers, active_customers, retention_rate) FROM '/data/powerbi_export/cohort_cells.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8', FORCE_NULL (eligible_customers, active_customers, retention_rate))
\copy pbi_reference.weighted_retention (month_offset, eligible_all, active_all, retention_all, eligible_excl_first, active_excl_first, retention_excl_first) FROM '/data/powerbi_export/weighted_retention.csv' WITH (FORMAT csv, HEADER true, ENCODING 'UTF8', FORCE_NULL (eligible_all, active_all, retention_all, eligible_excl_first, active_excl_first, retention_excl_first))

COMMIT;

ANALYZE retail.fact_sales;

-- -----------------------------------------------------------------------------
-- 3. Post-load check A: completeness of the import vs Power BI (exact match)
-- -----------------------------------------------------------------------------
\echo
\echo '=== Check A: imported data vs Power BI model ==='

WITH loaded_totals AS (
    SELECT
        COUNT(*)                    AS fact_rows,
        COUNT(DISTINCT customer_id) AS total_customers,
        COUNT(DISTINCT invoice)     AS total_orders,
        SUM(revenue)                AS total_revenue
    FROM retail.fact_sales
),
sql_values (check_name, kpi_name, sql_value) AS (
    SELECT 'Transaction rows',   'fact_rows',       fact_rows::NUMERIC       FROM loaded_totals
    UNION ALL
    SELECT 'Distinct customers', 'total_customers', total_customers::NUMERIC FROM loaded_totals
    UNION ALL
    SELECT 'Distinct invoices',  'total_orders',    total_orders::NUMERIC    FROM loaded_totals
    UNION ALL
    SELECT 'Product revenue',    'total_revenue',   total_revenue            FROM loaded_totals
)
SELECT
    s.check_name,
    r.kpi_value               AS power_bi_value,
    s.sql_value,
    s.sql_value - r.kpi_value AS difference,
    CASE
        WHEN r.kpi_value IS NULL       THEN 'NO REFERENCE'
        WHEN s.sql_value = r.kpi_value THEN 'PASS'
        ELSE 'FAIL'
    END                       AS status
FROM sql_values AS s
LEFT JOIN pbi_reference.kpi AS r
    ON r.kpi_name = s.kpi_name;

-- -----------------------------------------------------------------------------
-- 4. Post-load check B: integrity of the export (every count must be 0)
--    These are assertions on the cleaned data, not cleaning steps.
-- -----------------------------------------------------------------------------
\echo '=== Check B: integrity rules (failing rows must be 0) ==='

WITH rule_violations AS (
    SELECT
        COUNT(*)                                                             AS total_rows,
        COUNT(*) FILTER (WHERE revenue <> quantity * price)                  AS revenue_mismatch,
        COUNT(*) FILTER (WHERE invoice_day <> invoice_date::DATE)            AS day_mismatch,
        COUNT(*) FILTER (WHERE invoice_date <> DATE_TRUNC('minute', invoice_date)) AS sub_minute_time,
        COUNT(*) FILTER (WHERE invoice LIKE 'C%')                            AS cancellation_invoice,
        COUNT(*) FILTER (WHERE quantity <= 0 OR price <= 0)                  AS non_positive_line,
        COUNT(*) FILTER (WHERE quantity >= 50000)                            AS extreme_quantity,
        COUNT(*) FILTER (WHERE UPPER(TRIM(stock_code)) !~ '^[0-9]{5}')       AS non_product_code
    FROM retail.fact_sales
),
duplicate_lines AS (
    -- Power Query removed exact duplicates across these eight source columns.
    SELECT COUNT(*) - COUNT(DISTINCT (invoice, stock_code, description, quantity,
                                      invoice_date, price, country, customer_id)) AS duplicate_rows
    FROM retail.fact_sales
)
SELECT
    rule.check_name,
    rule.failing_rows,
    CASE
        WHEN v.total_rows = 0      THEN 'NO DATA'   -- an empty table must not pass
        WHEN rule.failing_rows = 0 THEN 'PASS'
        ELSE 'FAIL'
    END AS status
FROM rule_violations AS v
CROSS JOIN duplicate_lines AS d
CROSS JOIN LATERAL (
    VALUES
        ('Revenue = quantity x price',                  v.revenue_mismatch),
        ('invoice_day = date part of invoice_date',     v.day_mismatch),
        ('invoice_date has minute precision',           v.sub_minute_time),
        ('No cancellation invoices (prefix C)',         v.cancellation_invoice),
        ('Quantity and price are positive',             v.non_positive_line),
        ('Quantity below 50,000',                       v.extreme_quantity),
        ('Product codes only (5 leading digits)',       v.non_product_code),
        ('No duplicates across the 8 source columns',   d.duplicate_rows)
) AS rule (check_name, failing_rows);

-- -----------------------------------------------------------------------------
-- 5. Post-load check C: shape of the imported tables (informational)
-- -----------------------------------------------------------------------------
\echo '=== Check C: loaded tables ==='

SELECT 'retail.fact_sales' AS table_name, COUNT(*) AS row_count,
       MIN(invoice_day)::TEXT AS first_value, MAX(invoice_day)::TEXT AS last_value
FROM retail.fact_sales
UNION ALL
SELECT 'pbi_reference.kpi', COUNT(*), NULL, NULL FROM pbi_reference.kpi
UNION ALL
SELECT 'pbi_reference.customer_rfm', COUNT(*), MIN(customer_id), MAX(customer_id) FROM pbi_reference.customer_rfm
UNION ALL
SELECT 'pbi_reference.segment_summary', COUNT(*), NULL, NULL FROM pbi_reference.segment_summary
UNION ALL
SELECT 'pbi_reference.cohort_cells', COUNT(*), MIN(cohort_month), MAX(cohort_month) FROM pbi_reference.cohort_cells
UNION ALL
SELECT 'pbi_reference.weighted_retention', COUNT(*), MIN(month_offset)::TEXT, MAX(month_offset)::TEXT FROM pbi_reference.weighted_retention;
