# SQL Module: RFM, Cohort Retention and SQL vs DAX Validation

This module re-implements the project's RFM segmentation and cohort retention logic in PostgreSQL 17 and cross-validates every result against the Power BI (DAX) implementation.

**Validation outcome:** all 19 comparable checks match. They cover the headline KPIs, all 5,852 customers (10 fields each), 48 segment measures, 12 percentile thresholds, 325 cohort cells and 26 weighted-retention values. The raw row count is upstream of SQL and is reported as out of scope. See [`results/validation_report.csv`](results/validation_report.csv).

> **What the validation proves.** Both branches read the same cleaned dataset (the Power Query output `Fact_Sales`). Matching results confirm that the **analytical logic** (RFM scoring, segmentation, cohort eligibility, weighted retention) is implemented consistently. They do **not** independently validate the upstream Power Query cleaning.

## Contents

1. [Architecture](#architecture)
2. [Setup and run](#setup-and-run)
3. [Database objects](#database-objects)
4. [01 – Tables, import and data checks](#01--tables-import-and-data-checks)
5. [02 – RFM segmentation](#02--rfm-segmentation)
6. [03 – Cohort retention](#03--cohort-retention)
7. [04 – SQL vs DAX validation](#04--sql-vs-dax-validation)
8. [05 – Result files](#05--result-files)
9. [Limitations](#limitations)

## Architecture

```text
online_retail_II.xlsx ─► Power Query (cleaning) ─► Fact_Sales (Power BI model)
                                                        │
                ┌───────────────────────────────────────┴───────────────────────────────┐
                ▼                                                                       ▼
  Branch 1 – Power BI (unchanged)                                    Branch 2 – PostgreSQL 17 (Docker)
  star schema · DAX · dashboard                                      retail.fact_sales   (DAX Studio export)
                │                                                     ├─ 02 RFM views
                │ DAX Studio export                                   └─ 03 cohort views
                ▼                                                                       │
  pbi_reference.*  (Power BI results) ─────────► 04 validation ◄───────────────────────┘
                                                      │
                                                      ▼
                                            05 results/*.csv (aggregated)
```

Power BI keeps its Excel source; PostgreSQL is a parallel branch for SQL analysis and validation.

| File | Purpose |
|---|---|
| [`reference/powerbi_reference_queries.dax`](reference/powerbi_reference_queries.dax) | Six DAX queries: the cleaned `Fact_Sales` and the Power BI reference results |
| [`01_create_tables.sql`](01_create_tables.sql) | Tables, import, data-quality and integrity checks |
| [`02_rfm_segmentation.sql`](02_rfm_segmentation.sql) | RFM metrics, percentile scoring, segments, win-back list |
| [`03_cohort_retention.sql`](03_cohort_retention.sql) | Cohort matrix and weighted retention |
| [`04_validation.sql`](04_validation.sql) | SQL vs DAX comparison and validation report |
| [`05_export_results.sql`](05_export_results.sql) | Writes aggregated results to `results/` |
| [`results/`](results/) | Aggregated outputs only: no transaction- or customer-level data |

## Setup and run

**Prerequisites:** Docker Desktop, Power BI Desktop and [DAX Studio](https://daxstudio.org) (free). `psql` runs inside the container, so no local PostgreSQL installation is needed.

1. **Credentials.** Copy `.env.example` to `.env` in the project root and set a password. `.env` is excluded from Git.

2. **Start PostgreSQL.**

   ```bash
   docker compose up -d
   ```

3. **Export from Power BI.** Open `OnlineRetail_Dashboard.pbix` in Power BI Desktop. No refresh is needed: the model already contains the data. Then open DAX Studio from **External Tools**, set **Output → File**, and run each query in [`reference/powerbi_reference_queries.dax`](reference/powerbi_reference_queries.dax) separately. Save each result as comma-delimited UTF-8 CSV in `data/powerbi_export/`:

   | Query | File | Rows |
   |---|---|---:|
   | Q1 | `fact_sales.csv` | 776,575 |
   | Q2 | `kpi_reference.csv` | 31 |
   | Q3 | `customer_rfm.csv` | 5,852 |
   | Q4 | `segment_summary.csv` | 6 |
   | Q5 | `cohort_cells.csv` | 325 |
   | Q6 | `weighted_retention.csv` | 13 |

   The queries format dates and decimals with the `en-US` locale, so the files do not depend on Windows regional settings. `data/` is excluded from Git.

4. **Run the scripts in order.**

   ```bash
   docker compose exec postgres sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f /sql/01_create_tables.sql'
   docker compose exec postgres sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f /sql/02_rfm_segmentation.sql'
   docker compose exec postgres sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f /sql/03_cohort_retention.sql'
   docker compose exec postgres sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f /sql/04_validation.sql'
   docker compose exec postgres sh -c 'psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" -f /sql/05_export_results.sql'
   ```

   Every script can be re-run. Script 01 truncates and reloads all tables in one transaction, so rows are never duplicated. Scripts 02–04 replace views, and 05 overwrites the result files. Starting from an empty database (`docker compose down -v`), the full run reproduces byte-identical result files.

## Database objects

| Schema | Objects | Role |
|---|---|---|
| `retail` | `fact_sales` | Cleaned transactions, one row per retained invoice product line |
| `retail` | `customer_rfm_metrics`, `rfm_thresholds`, `customer_rfm`, `rfm_segment_summary`, `high_value_at_risk` | RFM views (02) |
| `retail` | `customer_monthly_activity`, `cohort_retention`, `cohort_retention_matrix`, `weighted_retention` | Cohort views (03) |
| `pbi_reference` | `kpi`, `customer_rfm`, `segment_summary`, `cohort_cells`, `weighted_retention` | Power BI results, used only for validation |
| `validation` | `customer_rfm_comparison`, `segment_comparison`, `threshold_comparison`, `cohort_cell_comparison`, `weighted_retention_comparison`, `validation_report` | Comparison views (04) |

Column mapping for `retail.fact_sales` (Power BI names kept in `snake_case`):

| Power BI (`Fact_Sales`) | PostgreSQL | Type | Note |
|---|---|---|---|
| `Invoice` | `invoice` | `TEXT` | Identifier |
| `StockCode` | `stock_code` | `TEXT` | |
| `Description` | `description` | `TEXT` | |
| `Quantity` | `quantity` | `INTEGER` | |
| `InvoiceDate` | `invoice_date` | `TIMESTAMP` | |
| `Price` | `price` | `NUMERIC(19,4)` | Power BI fixed decimal: exact, no float rounding |
| `CustomerID` | `customer_id` | `TEXT` | Identifier, not a quantity |
| `Country` | `country` | `TEXT` | |
| `InvoiceDay` | `invoice_day` | `DATE` | |
| `Revenue` | `revenue` | `NUMERIC(19,4)` | `quantity × price` |

The DAX calculated columns `CohortIndex` and `Market Group` are deliberately not imported: the SQL branch derives its own cohort logic.

## 01 – Tables, import and data checks

**Purpose:** load the cleaned data and confirm the import is complete and correct, without repeating any data cleaning.

**Processing order:**
1. Create the tables if they do not exist.
2. Run `BEGIN` → `TRUNCATE` → `\copy` × 6 → `COMMIT`. A failed load rolls back and keeps the previous data.
3. Run the post-load checks.

`\copy` is a psql command: the client reads the file and streams it to the server. `FORCE_NULL` turns empty values, quoted or not, into `NULL`. This matters for cohort cells that are BLANK in Power BI.

**Post-load checks (actual results):**

| Check | Result |
|---|---|
| A. Rows / distinct customers / distinct invoices / revenue vs Power BI | 776,575 / 5,852 / 36,592 / £16,822,914.77: **exact match** |
| B. `revenue = quantity × price`; `invoice_day` = date part of `invoice_date`; minute-precision timestamps | 0 failing rows |
| B. Cleaning rules still hold: no `C` invoices, positive quantity and price, quantity < 50,000, product codes only, no duplicates across the 8 source columns | 0 failing rows |
| C. Shape of every loaded table | all row counts as expected |

The checks use conditional aggregation (`COUNT(*) FILTER (WHERE …)`) to evaluate all rules in one table scan. `CROSS JOIN LATERAL (VALUES …)` then unpivots the counts into one row per rule. An empty table reports `NO DATA` instead of passing.

## 02 – RFM segmentation

**Business question:** which customer segments generate the most revenue, and which high-value customers are at risk?

**Input → output:** `retail.fact_sales` → one row per customer (scores, segment), one row per segment, and a ranked win-back list.

| View | CTE / step | What it does |
|---|---|---|
| `customer_rfm_metrics` | `reference_date` | `MAX(invoice_day) + 1` = **2011-12-10**, derived from the data, never typed |
| | `customer_orders` | One row per customer: first and last purchase, `COUNT(DISTINCT invoice)`, `SUM(revenue)` |
| | final `SELECT` | `recency = snapshot_date - last_purchase_date` (whole days); the one-row CTE is attached with `CROSS JOIN` |
| `rfm_thresholds` | — | `PERCENTILE_CONT(ARRAY[0.2, 0.4, 0.6, 0.8]) WITHIN GROUP (ORDER BY …)` for R, F and M in one pass |
| `customer_rfm` | `scored` | `CASE` compares each value with the thresholds using `<=`, from the lowest threshold up. Recency is reversed. |
| | `segmented` | Segment rules in the DAX order; the first match wins |
| `rfm_segment_summary` | — | `GROUP BY segment`, plus `SUM(COUNT(*)) OVER ()` and `SUM(SUM(monetary)) OVER ()` for shares of the total |
| `high_value_at_risk` | — | At Risk with M score ≥ 4, ranked by `ROW_NUMBER() OVER (ORDER BY monetary DESC, customer_id)` |

**Window functions, and why each is used:**
- `SUM(…) OVER ()` runs **after** `GROUP BY`, over the grouped rows. Each segment can be divided by the portfolio total without a second query or a join.
- `ROW_NUMBER()` gives every customer a unique priority rank. `customer_id` breaks ties so the order is identical on every run.
- `PERCENTILE_CONT` is an **ordered-set aggregate**, not a window function: PostgreSQL does not allow it with `OVER`.

**Method decisions:**
- **`PERCENTILE.INC` (DAX) = `PERCENTILE_CONT` (PostgreSQL).** Both interpolate linearly at rank `p × (n − 1) + 1`. All 12 thresholds match: R `{20, 59, 187, 409}`, F `{1, 2, 4, 8}`, M `{284.51, 602.878, 1201.396, 2882.42}`.
- **Ties.** Customers with the same value always receive the same score. Frequency is heavily tied: the 20th percentile is 1 order, so all 1,619 one-order customers (27.7%) receive F = 1, which is more than 20%. `NTILE(5)` would force equal-sized buckets: it would change the F score of **923 customers** and split 4 frequency values across different scores, depending only on row order. The threshold method is therefore kept.
- **Floating point.** `PERCENTILE_CONT` returns `double precision`; for example, the monetary 80th percentile is `2882.4200000000005`. The closest customer is £0.68 away, so no score changes.

**Results** ([`results/rfm_summary.csv`](results/rfm_summary.csv)):

| Segment | Customers | Customer share | Revenue | Revenue share |
|---|---:|---:|---:|---:|
| Champions | 1,395 | 23.8% | £11,706,285.62 | 69.6% |
| Loyal | 1,185 | 20.2% | £2,474,395.75 | 14.7% |
| Recent | 511 | 8.7% | £274,740.11 | 1.6% |
| Need Attention | 421 | 7.2% | £229,002.87 | 1.4% |
| At Risk | 708 | 12.1% | £1,447,494.59 | 8.6% |
| Lost | 1,632 | 27.9% | £690,995.83 | 4.1% |

High-value At Risk: **323 customers** with £1,161,033.37 in historical revenue. The ranked list stays in the database (`retail.high_value_at_risk`) and is not exported.

**Common pitfalls avoided:** `COUNT(*)` instead of `COUNT(DISTINCT invoice)` would count product lines rather than orders. `NTILE` would split ties. `float` for money would break exact revenue reconciliation. A hard-coded snapshot date would become wrong if the data changed.

## 03 – Cohort retention

**Business question:** how often do customers come back in the months after their first observed purchase?

**Input → output:** `retail.fact_sales` → customer × month activity → cohort × month-index cells → matrix and weighted curve.

| View | CTE / step | What it does |
|---|---|---|
| `customer_monthly_activity` | `transaction_months` | `MIN(invoice_day) OVER (PARTITION BY customer_id)` attaches the first purchase date to every line. This is the SQL equivalent of `RELATED()` in the DAX `CohortIndex` column, and avoids a self-join. |
| | final `SELECT DISTINCT` | One row per customer per active month; `month_index = (year diff × 12) + month diff` |
| `cohort_retention` | `observation_window` | First day of the month that contains the last transaction (Dec 2011, incomplete) |
| | `cohort_sizes`, `active_counts` | `COUNT(DISTINCT customer_id)` per cohort, and per cohort × month index |
| | `cohort_grid` | Every cohort × `GENERATE_SERIES(0, 12)`, so months with no returning customer appear as **0**, not as a missing row |
| | final `SELECT` | Unobservable cells → `NULL`; rate = `active / NULLIF(cohort_size, 0)` |
| `cohort_retention_matrix` | — | Conditional aggregation `MAX(…) FILTER (WHERE month_index = n)` pivots months into columns |
| `weighted_retention` | `flagged_cells` | `MIN(cohort_month) OVER ()` flags the first cohort on every row; `FILTER` computes both variants in one pass |

**Method decisions:**
- **Month index = calendar-month difference**, matching DAX `DATEDIFF(…, MONTH)`. PostgreSQL's `age()` counts *complete* months, so it is not used.
- **Right censoring.** A cell (cohort, month n) is counted only when month n ended before the incomplete last month. Unobservable cells are `NULL` (BLANK in Power BI) and never 0. The Dec 2011 cohort (28 customers) is never observable.
- **Weighted, not averaged.** Weighted retention is `SUM(active) / SUM(eligible)`. For M1 it is **23.34%**; the simple average of cohort rates would be 21.29%, because it gives the 72-customer Jan 2011 cohort the same weight as the 951-customer Dec 2009 cohort.
- **Incomplete last month (check only).** Counting December 2011 would add the Nov 2011 cohort's M1 after only 9 days of observation (27 of 191 customers, 14.14%). That would lower M1 to 23.04%, which is why the month is excluded.
- **Left truncation.** The first observed purchase is not necessarily the first-ever purchase: the Dec 2009 cohort (951 customers) includes long-standing customers. Excluding it lowers M1 to **20.97%**.

**Results** ([`results/cohort_retention.csv`](results/cohort_retention.csv), [`results/weighted_retention.csv`](results/weighted_retention.csv)):

| Month | All eligible cohorts | Excluding first cohort (2009-12) |
|---|---:|---:|
| M1 | 23.34% | 20.97% |
| M3 | 24.98% | 21.09% |
| M6 | 22.17% | 18.45% |
| M12 | 22.74% | 18.43% |

## 04 – SQL vs DAX validation

Every comparison uses a `FULL OUTER JOIN`, so an item that exists on one side only is reported, not silently dropped.

| Rule | Applied to |
|---|---|
| Exact | Counts, dates, scores, segment labels, revenue (`NUMERIC`, 4 dp) |
| Within 1e-9 | Rates, averages, percentile thresholds (Power BI values were exported with 12 decimals) |
| At 4 dp | Average monetary: DAX `AVERAGE` over a fixed-decimal column returns a fixed-decimal result rounded to 4 dp, while SQL `AVG` keeps full precision. Raw differences are below £0.0001. |

`IS NOT DISTINCT FROM` treats `NULL = NULL` as equal. An unobservable cohort cell must therefore be `NULL` on both sides; a 0 on one side is a mismatch.

**Validation report** ([`results/validation_report.csv`](results/validation_report.csv)):

| KPI | Power BI Result | SQL Result | Difference | Status |
|---|---:|---:|---:|---|
| Raw transaction rows | 1,067,371 (README) | — | — | Out of SQL scope (upstream) |
| Cleaned transaction rows | 776,575 | 776,575 | 0 | Match |
| Total customers | 5,852 | 5,852 | 0 | Match |
| Gross product revenue | £16,822,914.77 | £16,822,914.77 | 0 | Match |
| Champions share of customers | 23.8380% | 23.8380% | < 1e-9 | Match |
| Champions revenue contribution | 69.5854% | 69.5854% | < 1e-9 | Match |
| High-value At Risk customers | 323 | 323 | 0 | Match |
| Weighted M1 retention | 23.3446% | 23.3446% | < 1e-9 | Match |
| M1 excluding first cohort | 20.9739% | 20.9739% | < 1e-9 | Match |
| Weighted M3 / M6 / M12 (both variants) | 6 values | 6 values | < 1e-9 | Match |
| Customer-level RFM | 5,852 customers | 5,852 match | 0 | Match |
| Segment summary | 48 measures | 48 match | 0 | Match |
| RFM percentile thresholds | 12 | 12 match | 0 | Match |
| Cohort matrix cells | 325 | 325 match | 0 | Match |
| Weighted retention curve | 26 | 26 match | 0 | Match |

The CSV holds full-precision values and an explanation for every row.

## 05 – Result files

| File | Grain |
|---|---|
| `rfm_summary.csv` | One row per segment |
| `cohort_retention.csv` | One row per cohort; columns `m0`–`m12` (ratios; blank = not observable) |
| `weighted_retention.csv` | One row per month index, both variants |
| `validation_report.csv` | One row per check |

`COPY (…) TO STDOUT \g /results/<file>` lets psql write the file on the client side, so each export query can span several readable lines.

## Limitations

- **Shared source.** Both branches use the same cleaned `Fact_Sales`. The validation confirms the analytical logic, not the Power Query cleaning or the raw row count (1,067,371), which is upstream of SQL.
- **Export dependency.** The SQL branch starts from a DAX Studio export of the model. A model refresh requires a new export.
- **Static snapshot.** RFM scores use a fixed reference date (2011-12-10). Segments are behavioural labels, not churn predictions.
- **Observation window.** Data covers Dec 2009 – Dec 2011. Retention is right-censored for recent cohorts and left-truncated for the first cohort.
