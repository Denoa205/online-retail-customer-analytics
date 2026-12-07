-- =============================================================================
-- 02_rfm_segmentation.sql
--
-- Business question : Which customer segments generate the most revenue, and
--                     which high-value customers are at risk of churning?
-- Purpose           : Re-implement the Power BI RFM logic (Dim_Customer +
--                     R_Score / F_Score / M_Score / Segment) in PostgreSQL.
-- Input             : retail.fact_sales (one row per invoice product line)
-- Output (views)    : retail.customer_rfm_metrics  one row per customer: R, F, M
--                     retail.rfm_thresholds        one row: quintile thresholds
--                     retail.customer_rfm          one row per customer: scores + segment
--                     retail.rfm_segment_summary   one row per segment
--                     retail.high_value_at_risk    At Risk customers with M score >= 4
-- Run               : docker compose exec postgres sh -c
--                       'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f /sql/02_rfm_segmentation.sql'
-- Re-run            : Safe. Views are replaced; no data is written.
--
-- Logic kept from the Power BI model (see dax/measures.md):
--   * Reference (snapshot) date = last invoice day in the data + 1 day.
--   * Recency   = days from the last purchase day to the snapshot date.
--   * Frequency = number of distinct invoices.
--   * Monetary  = sum of product revenue.
--   * Scores 1-5 from the 20/40/60/80th percentiles (PERCENTILE.INC in DAX,
--     PERCENTILE_CONT here: both interpolate linearly at rank p*(n-1)+1).
--     A value is compared with "<=" from the lowest threshold up, so equal
--     values always receive the same score.
--   * Segment rules use R and F only, first match wins.
-- =============================================================================

\set ON_ERROR_STOP on

-- -----------------------------------------------------------------------------
-- 1. Customer-level R, F, M
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW retail.customer_rfm_metrics AS
WITH reference_date AS (
    -- Derived from the data (never typed in): 2011-12-09 + 1 day.
    SELECT MAX(invoice_day) + 1 AS snapshot_date
    FROM retail.fact_sales
),
customer_orders AS (
    -- Collapse transaction lines to one row per customer.
    SELECT
        customer_id,
        MIN(invoice_day)        AS first_purchase_date,
        MAX(invoice_day)        AS last_purchase_date,
        COUNT(DISTINCT invoice) AS frequency,   -- an invoice has many lines: count it once
        SUM(revenue)            AS monetary
    FROM retail.fact_sales
    GROUP BY customer_id
)
SELECT
    co.customer_id,
    co.first_purchase_date,
    co.last_purchase_date,
    rd.snapshot_date,
    rd.snapshot_date - co.last_purchase_date AS recency,   -- DATE - DATE = whole days
    co.frequency,
    co.monetary
FROM customer_orders AS co
CROSS JOIN reference_date AS rd;   -- one-row CTE: attaches the snapshot date to every customer

-- -----------------------------------------------------------------------------
-- 2. Quintile thresholds (one row)
--    PERCENTILE_CONT is an ordered-set aggregate, not a window function:
--    it returns one value per group (here: all customers). Passing an array of
--    fractions returns all four thresholds in a single pass.
--    Array index: [1] = 20th, [2] = 40th, [3] = 60th, [4] = 80th percentile.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW retail.rfm_thresholds AS
SELECT
    PERCENTILE_CONT(ARRAY[0.2, 0.4, 0.6, 0.8]) WITHIN GROUP (ORDER BY recency)   AS recency_thresholds,
    PERCENTILE_CONT(ARRAY[0.2, 0.4, 0.6, 0.8]) WITHIN GROUP (ORDER BY frequency) AS frequency_thresholds,
    PERCENTILE_CONT(ARRAY[0.2, 0.4, 0.6, 0.8]) WITHIN GROUP (ORDER BY monetary)  AS monetary_thresholds
FROM retail.customer_rfm_metrics;

-- -----------------------------------------------------------------------------
-- 3. Scores and segment (one row per customer)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW retail.customer_rfm AS
WITH scored AS (
    SELECT
        m.customer_id,
        m.first_purchase_date,
        m.last_purchase_date,
        m.recency,
        m.frequency,
        m.monetary,
        -- Recency is reversed: a more recent purchase (fewer days) scores higher.
        CASE
            WHEN m.recency <= t.recency_thresholds[1] THEN 5
            WHEN m.recency <= t.recency_thresholds[2] THEN 4
            WHEN m.recency <= t.recency_thresholds[3] THEN 3
            WHEN m.recency <= t.recency_thresholds[4] THEN 2
            ELSE 1
        END AS r_score,
        CASE
            WHEN m.frequency <= t.frequency_thresholds[1] THEN 1
            WHEN m.frequency <= t.frequency_thresholds[2] THEN 2
            WHEN m.frequency <= t.frequency_thresholds[3] THEN 3
            WHEN m.frequency <= t.frequency_thresholds[4] THEN 4
            ELSE 5
        END AS f_score,
        CASE
            WHEN m.monetary <= t.monetary_thresholds[1] THEN 1
            WHEN m.monetary <= t.monetary_thresholds[2] THEN 2
            WHEN m.monetary <= t.monetary_thresholds[3] THEN 3
            WHEN m.monetary <= t.monetary_thresholds[4] THEN 4
            ELSE 5
        END AS m_score
    FROM retail.customer_rfm_metrics AS m
    CROSS JOIN retail.rfm_thresholds AS t
),
segmented AS (
    -- Same rule order as the DAX Segment column: the first matching rule wins.
    SELECT
        s.*,
        CASE
            WHEN r_score >= 4 AND f_score >= 4 THEN 'Champions'
            WHEN r_score >= 3 AND f_score >= 3 THEN 'Loyal'
            WHEN r_score >= 4 AND f_score <= 2 THEN 'Recent'
            WHEN r_score <= 2 AND f_score >= 3 THEN 'At Risk'
            WHEN r_score <= 2 AND f_score <= 2 THEN 'Lost'
            ELSE 'Need Attention'
        END AS segment
    FROM scored AS s
)
SELECT
    customer_id,
    first_purchase_date,
    last_purchase_date,
    recency,
    frequency,
    monetary,
    r_score,
    f_score,
    m_score,
    segment,
    -- Display order used in the Power BI report (SegmentOrder).
    CASE segment
        WHEN 'Champions'      THEN 1
        WHEN 'Loyal'          THEN 2
        WHEN 'Recent'         THEN 3
        WHEN 'Need Attention' THEN 4
        WHEN 'At Risk'        THEN 5
        WHEN 'Lost'           THEN 6
    END AS segment_order
FROM segmented;

-- -----------------------------------------------------------------------------
-- 4. Segment summary
--    SUM(...) OVER () is a window over the already-grouped rows (it runs after
--    GROUP BY), so each segment can be divided by the portfolio total without
--    a second query or a self-join.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW retail.rfm_segment_summary AS
SELECT
    segment_order,
    segment,
    COUNT(*)                                         AS customers,
    COUNT(*)::NUMERIC / SUM(COUNT(*)) OVER ()        AS customer_share,
    SUM(monetary)                                    AS revenue,
    SUM(monetary) / SUM(SUM(monetary)) OVER ()       AS revenue_share,
    AVG(recency)                                     AS avg_recency,
    AVG(frequency)                                   AS avg_frequency,
    AVG(monetary)                                    AS avg_monetary,
    COUNT(*) FILTER (WHERE segment = 'At Risk' AND m_score >= 4) AS high_value_at_risk
FROM retail.customer_rfm
GROUP BY segment_order, segment;

-- -----------------------------------------------------------------------------
-- 5. High-value At Risk customers (win-back priority list)
--    Customer-level: queried in the database, never exported to results/.
--    ROW_NUMBER ranks by historical spend; customer_id breaks ties so the
--    order is identical on every run.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW retail.high_value_at_risk AS
SELECT
    ROW_NUMBER() OVER (ORDER BY monetary DESC, customer_id) AS priority_rank,
    customer_id,
    last_purchase_date,
    recency,
    frequency,
    monetary,
    r_score,
    f_score,
    m_score
FROM retail.customer_rfm
WHERE segment = 'At Risk'
  AND m_score >= 4;

-- =============================================================================
-- Results
-- =============================================================================
\echo
\echo '=== Reference date and RFM thresholds ==='
SELECT
    (SELECT MAX(snapshot_date) FROM retail.customer_rfm_metrics) AS snapshot_date,
    recency_thresholds,
    frequency_thresholds,
    monetary_thresholds
FROM retail.rfm_thresholds;

\echo '=== Segment summary ==='
SELECT
    segment,
    customers,
    ROUND(customer_share * 100, 1) AS customer_share_pct,
    ROUND(revenue, 2)              AS revenue,
    ROUND(revenue_share * 100, 1)  AS revenue_share_pct,
    ROUND(avg_recency, 1)          AS avg_recency,
    ROUND(avg_frequency, 2)        AS avg_frequency,
    ROUND(avg_monetary, 2)         AS avg_monetary
FROM retail.rfm_segment_summary
ORDER BY segment_order;

\echo '=== R x F grid: customers per R score (rows) and F score (columns) ==='
-- Conditional aggregation pivots F scores into columns.
SELECT
    r_score,
    COUNT(*) FILTER (WHERE f_score = 1) AS f1,
    COUNT(*) FILTER (WHERE f_score = 2) AS f2,
    COUNT(*) FILTER (WHERE f_score = 3) AS f3,
    COUNT(*) FILTER (WHERE f_score = 4) AS f4,
    COUNT(*) FILTER (WHERE f_score = 5) AS f5
FROM retail.customer_rfm
GROUP BY r_score
ORDER BY r_score DESC;

\echo '=== High-value At Risk: total and top 10 by historical spend ==='
SELECT COUNT(*) AS high_value_at_risk_customers, ROUND(SUM(monetary), 2) AS historical_revenue
FROM retail.high_value_at_risk;

SELECT priority_rank, customer_id, last_purchase_date, recency, frequency, ROUND(monetary, 2) AS monetary
FROM retail.high_value_at_risk
WHERE priority_rank <= 10
ORDER BY priority_rank;

-- -----------------------------------------------------------------------------
-- Method check: tied values
-- Shows how many customers share a value at each score boundary and what
-- NTILE(5) would do instead. NTILE forces five equal-sized buckets, so customers
-- with the SAME frequency can land in different buckets depending on row order.
-- The threshold method keeps ties together, which is why it is retained.
-- -----------------------------------------------------------------------------
\echo '=== Method check: score distribution (threshold method) ==='
SELECT 'F' AS dimension, f_score AS score, COUNT(*) AS customers,
       MIN(frequency)::NUMERIC AS min_value, MAX(frequency)::NUMERIC AS max_value
FROM retail.customer_rfm GROUP BY f_score
UNION ALL
SELECT 'R', r_score, COUNT(*), MIN(recency), MAX(recency)
FROM retail.customer_rfm GROUP BY r_score
UNION ALL
SELECT 'M', m_score, COUNT(*), MIN(monetary), MAX(monetary)
FROM retail.customer_rfm GROUP BY m_score
ORDER BY dimension, score;

\echo '=== Method check: NTILE(5) on frequency would change these F scores ==='
WITH ntile_scores AS (
    SELECT
        customer_id,
        frequency,
        f_score,
        NTILE(5) OVER (ORDER BY frequency, customer_id) AS ntile_f_score
    FROM retail.customer_rfm
),
split_values AS (
    -- Frequency values whose customers NTILE spreads over more than one bucket.
    SELECT frequency
    FROM ntile_scores
    GROUP BY frequency
    HAVING COUNT(DISTINCT ntile_f_score) > 1
)
SELECT
    (SELECT COUNT(*) FROM ntile_scores WHERE f_score <> ntile_f_score) AS customers_with_different_f_score,
    (SELECT COUNT(*) FROM split_values)                                AS frequency_values_split_by_ntile;
