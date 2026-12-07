-- =============================================================================
-- 04_validation.sql
--
-- Purpose  : Cross-validate the SQL results (02, 03) against the results
--            exported from Power BI (pbi_reference.*), at full precision:
--            headline KPIs, every customer, every segment measure, every RFM
--            threshold and every cohort cell.
-- Input    : retail.* views from 02 and 03, pbi_reference.* tables from 01
-- Output   : validation.customer_rfm_comparison   one row per customer
--            validation.segment_comparison        one row per segment x measure
--            validation.threshold_comparison      one row per RFM threshold
--            validation.cohort_cell_comparison    one row per cohort x month index
--            validation.weighted_retention_comparison  one row per month index x variant
--            validation.validation_report         the summary report
-- Run      : docker compose exec postgres sh -c
--              'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f /sql/04_validation.sql'
-- Re-run   : Safe. Views are replaced; no data is written.
--
-- Comparison rules
--   exact      counts, dates, scores, segment labels and revenue (NUMERIC 4 dp)
--   tolerance  rates, averages and percentile thresholds: |SQL - Power BI| <= 1e-9.
--              Power BI values were exported with 12 decimals, so differences
--              around 1e-12 are export rounding, not logic differences.
--   4 dp       average monetary: DAX AVERAGE over a fixed-decimal (Currency)
--              column returns a fixed-decimal result rounded to 4 decimals,
--              while SQL AVG over NUMERIC keeps full precision.
--
-- Scope    : Both branches read the same cleaned Fact_Sales. A match validates
--            the analytical logic, not the upstream Power Query cleaning.
-- =============================================================================

\set ON_ERROR_STOP on

CREATE SCHEMA IF NOT EXISTS validation;

-- -----------------------------------------------------------------------------
-- 1. Customer level: every field of every customer
--    FULL OUTER JOIN also exposes customers present on one side only.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW validation.customer_rfm_comparison AS
SELECT
    COALESCE(s.customer_id, p.customer_id)            AS customer_id,
    s.customer_id IS NOT NULL                         AS in_sql,
    p.customer_id IS NOT NULL                         AS in_power_bi,
    s.segment                                         AS sql_segment,
    p.segment                                         AS power_bi_segment,
    s.first_purchase_date IS NOT DISTINCT FROM p.first_purchase_date
    AND s.last_purchase_date IS NOT DISTINCT FROM p.last_purchase_date
    AND s.recency      IS NOT DISTINCT FROM p.recency
    AND s.frequency    IS NOT DISTINCT FROM p.frequency
    AND s.monetary     IS NOT DISTINCT FROM p.monetary
    AND s.r_score      IS NOT DISTINCT FROM p.r_score
    AND s.f_score      IS NOT DISTINCT FROM p.f_score
    AND s.m_score      IS NOT DISTINCT FROM p.m_score
    AND s.segment      IS NOT DISTINCT FROM p.segment
    AND TO_CHAR(DATE_TRUNC('month', s.first_purchase_date), 'YYYY-MM')
                       IS NOT DISTINCT FROM p.cohort_month AS is_match
FROM retail.customer_rfm AS s
FULL OUTER JOIN pbi_reference.customer_rfm AS p
    ON p.customer_id = s.customer_id;

-- -----------------------------------------------------------------------------
-- 2. Segment level: 6 segments x 8 measures (unpivoted with LATERAL VALUES)
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW validation.segment_comparison AS
SELECT
    COALESCE(s.segment, p.segment) AS segment,
    m.measure,
    m.rule,
    m.power_bi_value,
    m.sql_value,
    CASE m.rule
        WHEN 'exact'     THEN m.sql_value = m.power_bi_value
        WHEN 'tolerance' THEN ABS(m.sql_value - m.power_bi_value) <= 1e-9
        WHEN '4 dp'      THEN ROUND(m.sql_value, 4) = m.power_bi_value
    END IS TRUE                    AS is_match
FROM retail.rfm_segment_summary AS s
FULL OUTER JOIN pbi_reference.segment_summary AS p
    ON p.segment = s.segment
CROSS JOIN LATERAL (
    VALUES
        ('customers',          'exact',     p.customers::NUMERIC,          s.customers::NUMERIC),
        ('revenue',            'exact',     p.revenue,                     s.revenue),
        ('customer_share',     'tolerance', p.customer_share,              s.customer_share),
        ('revenue_share',      'tolerance', p.revenue_share,               s.revenue_share),
        ('avg_recency',        'tolerance', p.avg_recency,                 s.avg_recency),
        ('avg_frequency',      'tolerance', p.avg_frequency,               s.avg_frequency),
        ('avg_monetary',       '4 dp',      p.avg_monetary,                s.avg_monetary),
        ('high_value_at_risk', 'exact',     p.high_value_at_risk::NUMERIC, s.high_value_at_risk::NUMERIC)
) AS m (measure, rule, power_bi_value, sql_value);

-- -----------------------------------------------------------------------------
-- 3. RFM thresholds: PERCENTILE_CONT (SQL) vs PERCENTILE.INC (DAX)
--    UNNEST ... WITH ORDINALITY turns each threshold array into rows and
--    keeps the position (1-4), which maps to the 20th-80th percentile.
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW validation.threshold_comparison AS
WITH sql_thresholds AS (
    SELECT
        d.metric || '_p' || (u.position * 20) AS kpi_name,
        u.threshold
    FROM retail.rfm_thresholds AS t
    CROSS JOIN LATERAL (
        VALUES
            ('recency',   t.recency_thresholds),
            ('frequency', t.frequency_thresholds),
            ('monetary',  t.monetary_thresholds)
    ) AS d (metric, thresholds)
    CROSS JOIN LATERAL UNNEST(d.thresholds) WITH ORDINALITY AS u (threshold, position)
)
SELECT
    COALESCE(s.kpi_name, p.kpi_name)                      AS threshold_name,
    p.kpi_value                                           AS power_bi_value,
    s.threshold                                           AS sql_value,
    (ABS(s.threshold::NUMERIC - p.kpi_value) <= 1e-9) IS TRUE AS is_match
FROM sql_thresholds AS s
FULL OUTER JOIN (
    SELECT kpi_name, kpi_value
    FROM pbi_reference.kpi
    WHERE kpi_name ~ '^(recency|frequency|monetary)_p[0-9]+$'
) AS p
    ON p.kpi_name = s.kpi_name;

-- -----------------------------------------------------------------------------
-- 4. Cohort cells: 25 cohorts x month index 0-12
--    IS NOT DISTINCT FROM treats NULL = NULL as equal, so a cell that is not
--    observable must be NULL on BOTH sides to match (0 would not match NULL).
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW validation.cohort_cell_comparison AS
SELECT
    COALESCE(s.cohort_month, p.cohort_month)                     AS cohort_month,
    COALESCE(s.month_index, p.month_offset)                      AS month_index,
    p.eligible_customers                                         AS power_bi_eligible,
    s.eligible_customers                                         AS sql_eligible,
    p.active_customers                                           AS power_bi_active,
    s.active_customers                                           AS sql_active,
    p.retention_rate                                             AS power_bi_rate,
    s.retention_rate                                             AS sql_rate,
    s.eligible_customers IS NOT DISTINCT FROM p.eligible_customers
    AND s.active_customers IS NOT DISTINCT FROM p.active_customers
    AND (s.retention_rate IS NULL) = (p.retention_rate IS NULL)
    AND COALESCE(ABS(s.retention_rate - p.retention_rate) <= 1e-9, TRUE) AS is_match
FROM (
    SELECT
        TO_CHAR(cohort_month, 'YYYY-MM') AS cohort_month,
        month_index,
        eligible_customers,
        active_customers,
        retention_rate
    FROM retail.cohort_retention
) AS s
FULL OUTER JOIN pbi_reference.cohort_cells AS p
    ON  p.cohort_month = s.cohort_month
    AND p.month_offset = s.month_index;

-- -----------------------------------------------------------------------------
-- 5. Weighted retention: 13 month indexes x 2 variants
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW validation.weighted_retention_comparison AS
SELECT
    COALESCE(s.month_index, p.month_offset) AS month_index,
    v.variant,
    v.power_bi_eligible,
    v.sql_eligible,
    v.power_bi_active,
    v.sql_active,
    v.power_bi_rate,
    v.sql_rate,
    (v.sql_eligible = v.power_bi_eligible
     AND v.sql_active = v.power_bi_active
     AND ABS(v.sql_rate - v.power_bi_rate) <= 1e-9) IS TRUE AS is_match
FROM retail.weighted_retention AS s
FULL OUTER JOIN pbi_reference.weighted_retention AS p
    ON p.month_offset = s.month_index
CROSS JOIN LATERAL (
    VALUES
        ('all eligible cohorts',
         p.eligible_all, s.eligible_all, p.active_all, s.active_all, p.retention_all, s.retention_all),
        ('excluding first cohort',
         p.eligible_excl_first, s.eligible_excl_first, p.active_excl_first, s.active_excl_first,
         p.retention_excl_first, s.retention_excl_first)
) AS v (variant, power_bi_eligible, sql_eligible, power_bi_active, sql_active, power_bi_rate, sql_rate);

-- -----------------------------------------------------------------------------
-- 6. Validation report
-- -----------------------------------------------------------------------------
CREATE OR REPLACE VIEW validation.validation_report AS
WITH sql_kpi (kpi_name, sql_value) AS (
    SELECT 'fact_rows',       COUNT(*)::NUMERIC                    FROM retail.fact_sales
    UNION ALL
    SELECT 'total_customers', COUNT(DISTINCT customer_id)::NUMERIC FROM retail.fact_sales
    UNION ALL
    SELECT 'total_revenue',   SUM(revenue)                         FROM retail.fact_sales
    UNION ALL
    SELECT 'champions_customer_share', customer_share FROM retail.rfm_segment_summary WHERE segment = 'Champions'
    UNION ALL
    SELECT 'champions_revenue_share',  revenue_share  FROM retail.rfm_segment_summary WHERE segment = 'Champions'
    UNION ALL
    SELECT 'high_value_at_risk_customers', COUNT(*)::NUMERIC FROM retail.high_value_at_risk
    UNION ALL
    SELECT 'retention_m' || month_index || '_all',        retention_all
    FROM retail.weighted_retention WHERE month_index IN (1, 3, 6, 12)
    UNION ALL
    SELECT 'retention_m' || month_index || '_excl_first', retention_excl_first
    FROM retail.weighted_retention WHERE month_index IN (1, 3, 6, 12)
),
kpi_checks AS (
    SELECT
        d.check_order,
        d.section,
        d.kpi,
        p.kpi_value AS power_bi_result,
        s.sql_value AS sql_result,
        d.rule,
        d.explanation
    FROM (
        VALUES
        (1,  'Headline KPI', 'Raw transaction rows', NULL, 'out of scope',
             'Counted in Power Query before cleaning (README: 1,067,371). Staging queries are not loaded into the model and the SQL branch starts from the cleaned export, so this step is upstream of SQL.'),
        (2,  'Headline KPI', 'Cleaned transaction rows', 'fact_rows', 'exact',
             'COUNT(*) of retail.fact_sales vs COUNTROWS(Fact_Sales). Same cleaned source: confirms a complete import, not an independent check of the cleaning.'),
        (3,  'Headline KPI', 'Total customers', 'total_customers', 'exact',
             'COUNT(DISTINCT customer_id) vs M_TotalCustomers.'),
        (4,  'Headline KPI', 'Gross product revenue (GBP)', 'total_revenue', 'exact',
             'SUM(revenue) in NUMERIC(19,4) vs M_TotalRevenue (fixed decimal). Exact comparison.'),
        (5,  'Headline KPI', 'Champions share of customers', 'champions_customer_share', 'tolerance',
             'Segment customers / all customers (SUM() OVER ()) vs M_Customer%. Rate compared within 1e-9.'),
        (6,  'Headline KPI', 'Champions revenue contribution', 'champions_revenue_share', 'tolerance',
             'Segment revenue / total revenue (SUM() OVER ()) vs M_Revenue%. Rate compared within 1e-9.'),
        (7,  'Headline KPI', 'High-value At Risk customers', 'high_value_at_risk_customers', 'exact',
             'Segment = At Risk and M score >= 4 vs M_SelectedHigh-valueAtRisk with no slicer applied.'),
        (8,  'Headline KPI', 'Weighted M1 retention', 'retention_m1_all', 'tolerance',
             'SUM(active) / SUM(eligible) over cohorts whose month 1 is fully observed vs M_RetentionM1.'),
        (9,  'Headline KPI', 'Weighted M1 retention excluding first cohort', 'retention_m1_excl_first', 'tolerance',
             'Same as M1 with the first observed cohort (2009-12) excluded vs M_RetentionM1 with that cohort deselected.'),
        (10, 'Cohort retention', 'Weighted M3 retention', 'retention_m3_all', 'tolerance',
             'Weighted rate at month 3 vs M_RetentionM3.'),
        (11, 'Cohort retention', 'Weighted M6 retention', 'retention_m6_all', 'tolerance',
             'Weighted rate at month 6 vs M_RetentionM6.'),
        (12, 'Cohort retention', 'Weighted M12 retention', 'retention_m12_all', 'tolerance',
             'Weighted rate at month 12 vs M_RetentionM12.'),
        (13, 'Cohort retention', 'Weighted M3 retention excluding first cohort', 'retention_m3_excl_first', 'tolerance',
             'Weighted rate at month 3 without the first cohort.'),
        (14, 'Cohort retention', 'Weighted M6 retention excluding first cohort', 'retention_m6_excl_first', 'tolerance',
             'Weighted rate at month 6 without the first cohort.'),
        (15, 'Cohort retention', 'Weighted M12 retention excluding first cohort', 'retention_m12_excl_first', 'tolerance',
             'Weighted rate at month 12 without the first cohort.')
    ) AS d (check_order, section, kpi, kpi_name, rule, explanation)
    LEFT JOIN pbi_reference.kpi AS p ON p.kpi_name = d.kpi_name
    LEFT JOIN sql_kpi           AS s ON s.kpi_name = d.kpi_name
),
-- Detailed checks: Power BI Result = items compared, SQL Result = items that match.
detail_checks AS (
    SELECT 16, 'Detailed check', 'Customer-level RFM (all customers)',
           COUNT(*)::NUMERIC, (COUNT(*) FILTER (WHERE is_match))::NUMERIC, 'exact',
           'Items = customers. Full outer join on customer_id; a customer matches when first/last purchase date, recency, frequency, monetary, R/F/M scores, segment and cohort month are all equal.'
    FROM validation.customer_rfm_comparison
    UNION ALL
    SELECT 17, 'Detailed check', 'Segment summary (6 segments x 8 measures)',
           COUNT(*)::NUMERIC, (COUNT(*) FILTER (WHERE is_match))::NUMERIC, 'exact',
           'Items = segment measures. Counts and revenue exact; shares and averages within 1e-9; average monetary at 4 dp because DAX AVERAGE over a fixed-decimal column returns a fixed-decimal (4 dp) value, while SQL AVG keeps full precision.'
    FROM validation.segment_comparison
    UNION ALL
    SELECT 18, 'Detailed check', 'RFM percentile thresholds (R, F, M x 20/40/60/80)',
           COUNT(*)::NUMERIC, (COUNT(*) FILTER (WHERE is_match))::NUMERIC, 'exact',
           'Items = thresholds. PERCENTILE_CONT and PERCENTILE.INC both interpolate at rank p*(n-1)+1; compared within 1e-9 because PERCENTILE_CONT returns double precision.'
    FROM validation.threshold_comparison
    UNION ALL
    SELECT 19, 'Detailed check', 'Cohort matrix cells (cohorts x months 0-12)',
           COUNT(*)::NUMERIC, (COUNT(*) FILTER (WHERE is_match))::NUMERIC, 'exact',
           'Items = cells. Eligible and active counts equal, NULL (not observable) on both sides for the same cells, and rates within 1e-9.'
    FROM validation.cohort_cell_comparison
    UNION ALL
    SELECT 20, 'Detailed check', 'Weighted retention curve (months 0-12 x 2 variants)',
           COUNT(*)::NUMERIC, (COUNT(*) FILTER (WHERE is_match))::NUMERIC, 'exact',
           'Items = month index x variant (all cohorts, excluding first cohort). Counts equal and rates within 1e-9.'
    FROM validation.weighted_retention_comparison
),
all_checks AS (
    SELECT check_order, section, kpi, power_bi_result, sql_result, rule, explanation FROM kpi_checks
    UNION ALL
    SELECT * FROM detail_checks
)
SELECT
    check_order,
    section,
    kpi,
    TRIM_SCALE(ROUND(power_bi_result, 12))              AS power_bi_result,
    TRIM_SCALE(ROUND(sql_result, 12))                   AS sql_result,
    TRIM_SCALE(ROUND(sql_result - power_bi_result, 12)) AS difference,
    CASE
        WHEN rule = 'out of scope'                                         THEN 'OUT OF SQL SCOPE (UPSTREAM)'
        WHEN rule = 'exact'     AND sql_result = power_bi_result           THEN 'MATCH'
        WHEN rule = 'tolerance' AND ABS(sql_result - power_bi_result) <= 1e-9 THEN 'MATCH'
        ELSE 'MISMATCH'
    END                                                 AS status,
    explanation
FROM all_checks;

-- =============================================================================
-- Results
-- =============================================================================
\echo
\echo '=== Validation report ==='
SELECT check_order, kpi, power_bi_result, sql_result, difference, status
FROM validation.validation_report
ORDER BY check_order;

\echo '=== Mismatches by check (all must be 0) ==='
SELECT 'customer_rfm'      AS comparison, COUNT(*) FILTER (WHERE NOT is_match) AS mismatches FROM validation.customer_rfm_comparison
UNION ALL
SELECT 'segment_summary',               COUNT(*) FILTER (WHERE NOT is_match) FROM validation.segment_comparison
UNION ALL
SELECT 'rfm_thresholds',                COUNT(*) FILTER (WHERE NOT is_match) FROM validation.threshold_comparison
UNION ALL
SELECT 'cohort_cells',                  COUNT(*) FILTER (WHERE NOT is_match) FROM validation.cohort_cell_comparison
UNION ALL
SELECT 'weighted_retention',            COUNT(*) FILTER (WHERE NOT is_match) FROM validation.weighted_retention_comparison;

\echo '=== Known type difference: average monetary (full precision vs Power BI 4 dp) ==='
SELECT segment, power_bi_value, sql_value, sql_value - power_bi_value AS raw_difference
FROM validation.segment_comparison
WHERE measure = 'avg_monetary'
ORDER BY segment;
