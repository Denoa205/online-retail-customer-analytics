# Online Retail Customer Analytics

**End-to-end data analysis | RFM Segmentation & Cohort Retention | Power BI**

An end-to-end analytics project exploring the sales performance and purchasing behaviour of 5,852 customers of a UK-based online gift retailer. The project transforms transaction-level data into an interactive Power BI report.

The analysis answers four business questions:

- What drives changes in product revenue: customer volume, purchase frequency or order value?
- Which customer segments contribute the most revenue, and which customers should be prioritised for retention?
- How often do customers return after their first observed purchase?
- Which markets offer opportunities for growth and diversification?

## Key Results

| Product Revenue | Customers | Average Order Value | Repeat Customer Rate | High-value At Risk |
| :---: | :---: | :---: | :---: | :---: |
| **£16.82M** | **5,852** | **£459.74** | **72.3%** | **323** |

Figures reflect the default, unfiltered analytical scope. Product revenue is positive merchandise sales from identified customers, not net revenue or profit.

## Business Insights & Recommendations

| Finding | Recommended action |
|---|---|
| **Purchase frequency is weakening.** Between two complete 12-month periods, revenue declined by 2.2% despite active customers increasing by 1.3%. Orders per customer fell by 4.3%, while average order value increased by 0.9%. | Test repeat-purchase incentives and monitor orders per customer and incremental revenue. |
| **Revenue is concentrated in Champions.** They represent 23.8% of customers but generate 69.6% of product revenue. Lost customers account for 27.9% of customers but only 4.1% of revenue. | Prioritise retention of Champions and allocate CRM resources according to customer value and expected response, not segment size alone. |
| **At Risk is a win-back opportunity.** 708 At Risk customers generated £1.45M in historical revenue. Of these, 323 have a Monetary score of at least 4. | Use the Customer Detail drill-through to build a targeted win-back list. Test personalised offers against a control group. |
| **Early retention is limited.** M1 retention is 23.34%, or 20.97% when the first observed cohort (Dec 2009) is excluded. | Test second-purchase campaigns and evaluate incremental M1 retention against a control group. |
| **Market and seasonal concentration matter.** The UK contributes 83.5% of product revenue; September–November account for approximately 36–38% of revenue in the two comparison periods. | Protect the core UK market, assess international opportunities and prepare inventory and marketing ahead of the observed peak season. |

These are proposed business actions, not measured campaign outcomes. Historical spending does not establish future customer value or recoverable revenue.

## Interactive Dashboard

### 1. Executive Overview

Monitor product revenue, orders, customers, average order value and changes between two comparable 12-month periods. Explore monthly trends, the top 10 international markets (excluding the UK) and UK revenue concentration using Year and Country slicers.

The comparison cards retain fixed 12-month periods rather than switching to calendar-year growth. UK revenue share ignores the Country slicer and always compares the UK with all markets in the selected year.

![Executive Overview](images/page1_overview.png)

### 2. Customer Segmentation (RFM)

Compare customer share and revenue share across six segments, examine the R × F heatmap and review segment performance. Portfolio-wide KPIs provide a stable benchmark while the Segment slicer filters the detailed visuals.

![RFM Segmentation](images/page2_rfm.png)

### 3. Cohort Retention

Explore weighted retention at months 1, 3, 6 and 12, a monthly cohort matrix and a weighted retention curve. The Cohort Month slicer supports sensitivity analysis; a report-page tooltip displays retention, eligible customers and active customers for the selected cohort cell.

![Cohort Retention](images/page3_cohort.png)

### 4. Customer Detail

Right-click a segment in the RFM report and select **Drill through → Customer Detail** to inspect individual customers. The page shows recency, order count, historical spending and R/F/M scores. Select M Scores 4 and 5 within At Risk to isolate the 323 high-value customers in the default portfolio.

![Customer Detail](images/page4_customer_detail.png)

## Dataset & Data Preparation

- **Source:** [Online Retail II (UCI) — Kaggle](https://www.kaggle.com/datasets/mashlyn/online-retail-ii-uci)
- **Observation period:** 1 December 2009 – 9 December 2011
- **Raw data:** 1,067,371 transaction lines across two Excel worksheets
- **Final analytical dataset:** 776,575 product-level sales lines
- **Currency:** GBP (£)

Power Query appends both worksheets and prepares the analytical dataset.

| Data preparation step | Rows remaining | Purpose |
|---|---:|---|
| Append raw worksheets | 1,067,371 | Combine the complete observation period |
| Exclude cancellation invoices (prefix `C`) | 1,047,877 | Restrict analysis to positive sales |
| Remove non-positive quantity or unit price | 1,041,670 | Exclude non-positive sales and adjustments |
| Exclude missing customer IDs | 805,549 | Enable customer-level analysis |
| Exclude quantity ≥ 50,000 | 805,547 | Limit the effect of two extreme quantity records |
| Remove exact duplicates across eight source fields | 779,423 | Reduce potential duplicate counting |
| Retain product lines only | 776,575 | Exclude service and adjustment codes under the project rule |

Each row count is the number of lines remaining after that step. IDs are treated as identifiers rather than numeric quantities; `Revenue = Quantity × Price`, and `InvoiceDay` is derived for the date relationship. The source workbook itself is never modified.

## Data Model

![Data Model](images/data_model.png)

The Power BI semantic model uses a star schema with a transaction-level fact table and customer/date dimensions.

| Table | Role |
|---|---|
| `Fact_Sales` | One row per retained invoice product line; contains quantities, prices, revenue and transaction attributes. |
| `Dim_Customer` | One row per customer; contains first and last observed purchase, RFM metrics, scores, segment and cohort month. |
| `Dim_Date` | Calendar dimension for monthly trends and the two fixed comparison periods. |
| `Dim_CohortAge` | Disconnected table containing month offsets 0–12, used as a cohort analysis axis. |
| Measure table | DAX measures for KPIs, period comparisons, RFM, retention and business insights. |

`Dim_Date[Date]` and `Dim_Customer[CustomerID]` each have an active one-to-many relationship with `Fact_Sales`, with single-direction filtering from dimension to fact. The cohort age table is intentionally disconnected; retention measures interpret the selected month offset.

## Analytical Methodology

### RFM Segmentation

The RFM snapshot date is **10 December 2011**, one day after the last observed transaction. Recency measures days since the last purchase, Frequency counts distinct invoices, and Monetary sums historical product revenue.

Each dimension is scored from 1 to 5 using quintile thresholds (`PERCENTILE.INC`). Lower Recency and higher Frequency or Monetary receive higher scores. Segment rules use R and F in the following priority order; M is used to prioritise customers within segments.

| Segment | Rule (first match wins) | Customers | Product Revenue |
|---|---|---:|---:|
| Champions | R ≥ 4 and F ≥ 4 | 1,395 | £11.71M |
| Loyal | R ≥ 3 and F ≥ 3 | 1,185 | £2.47M |
| Recent | R ≥ 4 and F ≤ 2 | 511 | £0.27M |
| At Risk | R ≤ 2 and F ≥ 3 | 708 | £1.45M |
| Lost | R ≤ 2 and F ≤ 2 | 1,632 | £0.69M |
| Need Attention | All remaining cases | 421 | £0.23M |

### Weighted Cohort Retention

Customers are grouped by the month of their **first observed purchase**. `CohortIndex` measures the number of calendar months since that purchase month; M0 is the starting month.

For each month offset, the numerator counts active customers and the denominator counts customers in cohorts with a complete observation window. The aggregated rate is the sum of active customers divided by the sum of eligible customers, rather than the arithmetic mean of cohort-level percentages.

| Month offset | All eligible cohorts | Excluding Dec 2009 |
|---|---:|---:|
| M1 | 23.34% | 20.97% |
| M3 | 24.98% | 21.09% |
| M6 | 22.17% | 18.45% |
| M12 | 22.74% | 18.43% |

Incomplete observation windows return `BLANK`; a genuine 0% means the window is complete but no customer returned. December 2011 is excluded from full-month retention.

### Comparable Sales Periods

- P1: December 2009 – November 2010
- P2: December 2010 – November 2011

The two periods contain 12 complete months each. Revenue, active customers, orders per customer and average order value are compared across these fixed windows.

See [DAX and Power Query documentation](dax/measures.md) for implementation details.

## Limitations

- **Revenue scope:** cancellation and non-positive lines, unidentified customers, non-product codes and selected extreme quantity records are excluded. Results are not net revenue, profit or the retailer's complete financial performance.
- **Cleaning assumptions:** exact duplicate removal and the quantity threshold may exclude legitimate transactions. These are explicit analytical choices, not universal retail accounting rules.
- **Partial final month:** data ends on 9 December 2011. The final point in the monthly revenue trend is not comparable to a full month.
- **Left censoring:** the first observed purchase is not necessarily the first-ever purchase. Excluding Dec 2009 is a sensitivity check, not proof of newly acquired customers.
- **Static segmentation:** RFM labels reflect the fixed snapshot and do not recalculate when report slicers change. At Risk and Lost are behavioural segments, not confirmed churn outcomes.
- **Retention interpretation:** eligible cohorts differ by month offset, and a customer may return after skipping a month. A change in the aggregate curve does not establish a seasonal or causal effect.

## How to Reproduce

### Power BI

1. Download `online_retail_II.xlsx` from the Kaggle dataset page linked above. The original dataset is not included in the repository.
2. Open `OnlineRetail_Dashboard.pbix` in Power BI Desktop.
3. If the Excel source path has changed, go to **Transform data → Data source settings → Change Source** and select the downloaded workbook.
4. Select **Refresh**, then explore the Overview, RFM Segmentation and Cohort pages. Access Customer Detail through drill-through.

## Repository Structure

```text
.
├── README.md
├── OnlineRetail_Dashboard.pbix
├── dax/
│   └── measures.md
└── images/
    ├── data_model.png
    ├── page1_overview.png
    ├── page2_rfm.png
    ├── page3_cohort.png
    └── page4_customer_detail.png
```

## Tools & Skills

**Power BI Desktop · Power Query (M) · DAX · Excel**

Data cleaning and transformation, relational data modelling, KPI design, RFM segmentation, weighted cohort analysis, interactive reporting and business recommendations.
