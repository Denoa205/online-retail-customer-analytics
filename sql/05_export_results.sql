-- =============================================================================
-- 05_export_results.sql
--
-- Purpose  : Write the aggregated SQL results to sql/results/ (mounted at
--            /results in the container). Only aggregated outputs are
--            exported: no transaction-level or customer-level data.
-- Input    : views from 02_rfm_segmentation.sql, 03_cohort_retention.sql and
--            04_validation.sql
-- Output   : results/rfm_summary.csv         one row per RFM segment
--            results/cohort_retention.csv    cohort matrix (blank = not observable)
--            results/weighted_retention.csv  weighted retention per month index
--            results/validation_report.csv   SQL vs DAX validation report
-- Run      : docker compose exec postgres sh -c
--              'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f /sql/05_export_results.sql'
-- Re-run   : Safe. Each file is overwritten with the current query result.
-- Note     : COPY ... TO STDOUT \g <file> lets psql write the file on the
--            client side, so the query can span several lines.
--            Rates are ratios (0.2334 = 23.34%), rounded to 6 decimals;
--            currency is rounded to 2 decimals.
-- =============================================================================

\set ON_ERROR_STOP on

COPY (
    SELECT
        segment,
        customers,
        ROUND(customer_share, 6) AS customer_share,
        ROUND(revenue, 2)        AS revenue,
        ROUND(revenue_share, 6)  AS revenue_share,
        ROUND(avg_recency, 2)    AS avg_recency_days,
        ROUND(avg_frequency, 2)  AS avg_frequency,
        ROUND(avg_monetary, 2)   AS avg_monetary,
        high_value_at_risk
    FROM retail.rfm_segment_summary
    ORDER BY segment_order
) TO STDOUT WITH (FORMAT csv, HEADER true) \g /results/rfm_summary.csv

COPY (
    SELECT
        TO_CHAR(cohort_month, 'YYYY-MM') AS cohort_month,
        cohort_size,
        ROUND(m0, 6)  AS m0,  ROUND(m1, 6)  AS m1,  ROUND(m2, 6)  AS m2,
        ROUND(m3, 6)  AS m3,  ROUND(m4, 6)  AS m4,  ROUND(m5, 6)  AS m5,
        ROUND(m6, 6)  AS m6,  ROUND(m7, 6)  AS m7,  ROUND(m8, 6)  AS m8,
        ROUND(m9, 6)  AS m9,  ROUND(m10, 6) AS m10, ROUND(m11, 6) AS m11,
        ROUND(m12, 6) AS m12
    FROM retail.cohort_retention_matrix
    ORDER BY cohort_month
) TO STDOUT WITH (FORMAT csv, HEADER true) \g /results/cohort_retention.csv

COPY (
    SELECT
        month_index,
        eligible_all,
        active_all,
        ROUND(retention_all, 6)        AS retention_all,
        eligible_excl_first,
        active_excl_first,
        ROUND(retention_excl_first, 6) AS retention_excl_first
    FROM retail.weighted_retention
    ORDER BY month_index
) TO STDOUT WITH (FORMAT csv, HEADER true) \g /results/weighted_retention.csv

COPY (
    SELECT
        section,
        kpi,
        power_bi_result,
        sql_result,
        difference,
        status,
        explanation
    FROM validation.validation_report
    ORDER BY check_order
) TO STDOUT WITH (FORMAT csv, HEADER true) \g /results/validation_report.csv

\echo 'Exported: rfm_summary.csv, cohort_retention.csv, weighted_retention.csv, validation_report.csv'
