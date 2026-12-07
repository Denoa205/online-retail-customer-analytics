-- =============================================================================
-- 03_cohort_retention.sql
--
-- Business question : How often do customers come back in the months after
--                     their first observed purchase?
-- Purpose           : Re-implement the Power BI cohort logic (CohortMonth,
--                     CohortIndex, M_CohortEligibleCustomers,
--                     M_CohortActiveCustomers, M_Retention%) in PostgreSQL.
-- Input             : retail.fact_sales
-- Output (views)    : retail.customer_monthly_activity  one row per customer x active month
--                     retail.cohort_retention           one row per cohort x month index (0-12)
--                     retail.cohort_retention_matrix    one row per cohort, months as columns
--                     retail.weighted_retention         one row per month index
-- Run               : docker compose exec postgres sh -c
--                       'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f /sql/03_cohort_retention.sql'
-- Re-run            : Safe. Views are replaced; no data is written.
--
-- Logic kept from the Power BI model (see dax/measures.md):
--   * Cohort month  = month of the customer's first observed purchase.
--   * Month index   = calendar months between cohort month and activity month
--                     (DAX DATEDIFF(..., MONTH) counts month boundaries; it is
--                     NOT the number of complete 30-day months).
--   * A cell (cohort, month n) is counted only when month n is fully observed:
--     it must end before the month that contains the last transaction. Data
--     ends on 2011-12-09, so December 2011 is never used.
--   * Not observable -> NULL (BLANK in Power BI). Observable with no returning
--     customer -> 0. These are different statements and are kept apart.
--   * Weighted retention = SUM(active) / SUM(eligible) across eligible cohorts,
--     not the average of cohort percentages.
-- Assumption (left truncation): the first observed purchase is not
--   necessarily the first-ever purchase. The Dec 2009 cohort contains customers
--   who already bought before the data starts.
-- =============================================================================

\set ON_ERROR_STOP on

-- -----------------------------------------------------------------------------
-- 1. Customer x month activity
--    MIN(invoice_day) OVER (PARTITION BY customer_id) attaches each customer's
--    first purchase date to every one of their transaction lines without
--    collapsing the rows (the SQL equivalent of RELATED() in the DAX
--    CohortIndex column). DISTINCT then reduces lines to one row per
--    customer per active month.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW retail.customer_monthly_activity AS
WITH transaction_months AS (
    SELECT
        customer_id,
        DATE_TRUNC('month', MIN(invoice_day) OVER (PARTITION BY customer_id))::DATE AS cohort_month,
        DATE_TRUNC('month', invoice_day)::DATE                                     AS activity_month
    FROM retail.fact_sales
)
SELECT DISTINCT
    customer_id,
    cohort_month,
    activity_month,
    -- Calendar-month difference: (year diff x 12) + month diff.
    ((EXTRACT(YEAR  FROM activity_month) - EXTRACT(YEAR  FROM cohort_month)) * 12
   +  (EXTRACT(MONTH FROM activity_month) - EXTRACT(MONTH FROM cohort_month)))::INTEGER AS month_index
FROM transaction_months;

-- -----------------------------------------------------------------------------
-- 2. Cohort x month index (long format)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW retail.cohort_retention AS
WITH observation_window AS (
    -- First day of the month that contains the last transaction. That month is
    -- incomplete (data ends on the 9th), so only earlier months are observable.
    SELECT DATE_TRUNC('month', MAX(invoice_day))::DATE AS incomplete_month_start
    FROM retail.fact_sales
),
cohort_sizes AS (
    SELECT
        cohort_month,
        COUNT(DISTINCT customer_id) AS cohort_size
    FROM retail.customer_monthly_activity
    GROUP BY cohort_month
),
active_counts AS (
    SELECT
        cohort_month,
        month_index,
        COUNT(DISTINCT customer_id) AS active_customers
    FROM retail.customer_monthly_activity
    WHERE month_index BETWEEN 0 AND 12
    GROUP BY cohort_month, month_index
),
cohort_grid AS (
    -- Every cohort x month index 0-12 (the range of Dim_CohortAge). Building the
    -- full grid makes months without returning customers appear as 0 instead
    -- of silently disappearing from the result.
    SELECT
        cs.cohort_month,
        cs.cohort_size,
        mi.month_index,
        (cs.cohort_month + MAKE_INTERVAL(months => mi.month_index))::DATE AS activity_month,
        (cs.cohort_month + MAKE_INTERVAL(months => mi.month_index))::DATE
            < ow.incomplete_month_start                                     AS is_observable
    FROM cohort_sizes AS cs
    CROSS JOIN GENERATE_SERIES(0, 12) AS mi (month_index)
    CROSS JOIN observation_window AS ow
)
SELECT
    g.cohort_month,
    g.month_index,
    g.activity_month,
    g.cohort_size,
    g.is_observable,
    CASE WHEN g.is_observable THEN g.cohort_size END                     AS eligible_customers,
    CASE WHEN g.is_observable THEN COALESCE(a.active_customers, 0) END   AS active_customers,
    CASE WHEN g.is_observable
         THEN COALESCE(a.active_customers, 0)::NUMERIC / NULLIF(g.cohort_size, 0)
    END                                                                   AS retention_rate
FROM cohort_grid AS g
LEFT JOIN active_counts AS a
    ON  a.cohort_month = g.cohort_month
    AND a.month_index  = g.month_index;

-- -----------------------------------------------------------------------------
-- 3. Cohort matrix (one row per cohort, month indexes as columns)
--    Conditional aggregation: each column keeps only the row of its month
--    index. MAX() is used because there is exactly one value per cell.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW retail.cohort_retention_matrix AS
SELECT
    cohort_month,
    MAX(cohort_size)                                     AS cohort_size,
    MAX(retention_rate) FILTER (WHERE month_index = 0)   AS m0,
    MAX(retention_rate) FILTER (WHERE month_index = 1)   AS m1,
    MAX(retention_rate) FILTER (WHERE month_index = 2)   AS m2,
    MAX(retention_rate) FILTER (WHERE month_index = 3)   AS m3,
    MAX(retention_rate) FILTER (WHERE month_index = 4)   AS m4,
    MAX(retention_rate) FILTER (WHERE month_index = 5)   AS m5,
    MAX(retention_rate) FILTER (WHERE month_index = 6)   AS m6,
    MAX(retention_rate) FILTER (WHERE month_index = 7)   AS m7,
    MAX(retention_rate) FILTER (WHERE month_index = 8)   AS m8,
    MAX(retention_rate) FILTER (WHERE month_index = 9)   AS m9,
    MAX(retention_rate) FILTER (WHERE month_index = 10)  AS m10,
    MAX(retention_rate) FILTER (WHERE month_index = 11)  AS m11,
    MAX(retention_rate) FILTER (WHERE month_index = 12)  AS m12
FROM retail.cohort_retention
GROUP BY cohort_month;

-- -----------------------------------------------------------------------------
-- 4. Weighted retention per month index
--    MIN(cohort_month) OVER () flags the first observed cohort on every row
--    (a window keeps the rows, unlike GROUP BY). FILTER then computes the
--    "excluding first cohort" variant in the same pass.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW retail.weighted_retention AS
WITH flagged_cells AS (
    SELECT
        month_index,
        eligible_customers,
        active_customers,
        is_observable,
        cohort_month = MIN(cohort_month) OVER () AS is_first_cohort
    FROM retail.cohort_retention
)
SELECT
    month_index,
    SUM(eligible_customers)                                         AS eligible_all,
    SUM(active_customers)                                           AS active_all,
    SUM(active_customers)::NUMERIC / NULLIF(SUM(eligible_customers), 0) AS retention_all,
    SUM(eligible_customers) FILTER (WHERE NOT is_first_cohort)      AS eligible_excl_first,
    SUM(active_customers)   FILTER (WHERE NOT is_first_cohort)      AS active_excl_first,
    SUM(active_customers)   FILTER (WHERE NOT is_first_cohort)::NUMERIC
        / NULLIF(SUM(eligible_customers) FILTER (WHERE NOT is_first_cohort), 0) AS retention_excl_first
FROM flagged_cells
WHERE is_observable
GROUP BY month_index;

-- =============================================================================
-- Results
-- =============================================================================
\echo
\echo '=== Cohort matrix: retention % (blank = not yet fully observable) ==='
SELECT
    TO_CHAR(cohort_month, 'YYYY-MM') AS cohort,
    cohort_size,
    ROUND(m0 * 100, 1)  AS m0,  ROUND(m1 * 100, 1)  AS m1,  ROUND(m2 * 100, 1)  AS m2,
    ROUND(m3 * 100, 1)  AS m3,  ROUND(m4 * 100, 1)  AS m4,  ROUND(m5 * 100, 1)  AS m5,
    ROUND(m6 * 100, 1)  AS m6,  ROUND(m7 * 100, 1)  AS m7,  ROUND(m8 * 100, 1)  AS m8,
    ROUND(m9 * 100, 1)  AS m9,  ROUND(m10 * 100, 1) AS m10, ROUND(m11 * 100, 1) AS m11,
    ROUND(m12 * 100, 1) AS m12
FROM retail.cohort_retention_matrix
ORDER BY cohort_month;

\echo '=== Weighted retention (all eligible cohorts vs excluding the first cohort) ==='
SELECT
    month_index,
    eligible_all,
    active_all,
    ROUND(retention_all * 100, 2)        AS retention_all_pct,
    eligible_excl_first,
    active_excl_first,
    ROUND(retention_excl_first * 100, 2) AS retention_excl_first_pct
FROM retail.weighted_retention
ORDER BY month_index;

-- -----------------------------------------------------------------------------
-- Method checks (validation only, not new KPIs)
-- -----------------------------------------------------------------------------
\echo '=== Method check: weighted vs simple average of cohort rates (M1) ==='
-- The simple average gives a small cohort (e.g. 72 customers) the same weight
-- as the largest one (951 customers), which is why it is NOT used as the KPI.
SELECT
    ROUND(w.retention_all * 100, 2)  AS weighted_m1_pct,
    ROUND(AVG(c.retention_rate) * 100, 2) AS simple_average_m1_pct
FROM retail.weighted_retention AS w
JOIN retail.cohort_retention   AS c
    ON  c.month_index = w.month_index
    AND c.is_observable
WHERE w.month_index = 1
GROUP BY w.retention_all;

\echo '=== Method check: M1 if the incomplete last month were counted ==='
-- The only extra M1 cell would be the cohort whose month 1 is the incomplete
-- month (observed for 9 days only), which would bias M1 downwards.
WITH partial_cell AS (
    SELECT
        c.cohort_month,
        c.cohort_size,
        (SELECT COUNT(*)
         FROM retail.customer_monthly_activity AS a
         WHERE a.cohort_month = c.cohort_month
           AND a.month_index  = 1)              AS active_customers
    FROM retail.cohort_retention AS c
    WHERE c.month_index = 1
      AND NOT c.is_observable
      AND c.activity_month = (SELECT DATE_TRUNC('month', MAX(invoice_day))::DATE FROM retail.fact_sales)
)
SELECT
    TO_CHAR(p.cohort_month, 'YYYY-MM')                     AS partial_cohort,
    p.cohort_size,
    p.active_customers,
    ROUND(p.active_customers::NUMERIC / p.cohort_size * 100, 2) AS partial_cohort_m1_pct,
    ROUND(w.retention_all * 100, 2)                        AS official_m1_pct,
    ROUND((w.active_all + p.active_customers)::NUMERIC
          / (w.eligible_all + p.cohort_size) * 100, 2)     AS m1_if_partial_month_counted_pct
FROM partial_cell AS p
CROSS JOIN retail.weighted_retention AS w
WHERE w.month_index = 1;
