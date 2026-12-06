# DAX and Power Query Reference

This document lists every formula used in the dashboard file [`OnlineRetail_Dashboard.pbix`](../OnlineRetail_Dashboard.pbix): all Power Query (M) queries, calculated tables and columns, and DAX measures. Formulas are extracted verbatim from the semantic model.

## Contents

1. [Data model](#1-data-model)
2. [Power Query (M)](#2-power-query-m)
3. [Calculated columns (DAX)](#3-calculated-columns-dax)
4. [Measures (DAX)](#4-measures-dax)
   - [Business Performance](#41-business-performance)
   - [Revenue Comparison](#42-revenue-comparison)
   - [RFM Analytics](#43-rfm-analytics)
   - [Cohort Analytics](#44-cohort-analytics)
   - [Customer Detail](#45-customer-detail)

## 1. Data model

| Table | Type | Built with | Role |
|---|---|---|---|
| `Fact_Sales` | Fact | Power Query | Cleaned product-level sales lines |
| `Dim_Customer` | Dimension | Power Query + DAX columns | One row per customer: RFM metrics, R/F/M scores, segment, cohort month |
| `Dim_Date` | Dimension | Power Query | Daily calendar with the 12-month comparison period column |
| `Dim_CohortAge` | Disconnected helper | Power Query | Month offsets since first purchase: 0–12 |
| `*_Measure` | Measure table | DAX | Holds all measures |

**Relationships** (one-to-many, single direction):

- `Dim_Customer[CustomerID]` → `Fact_Sales[CustomerID]`
- `Dim_Date[Date]` → `Fact_Sales[InvoiceDay]`

`Dim_CohortAge` has no relationship; cohort measures read the selected offset with `SELECTEDVALUE`.

**Power Query lineage:**

```text
Src_2009_2010 ─┐
Src_2010_2011 ─┴─► Stg_Sales_Raw ─► Stg_Sales_Clean ─► Stg_Sales_Dedup ─► Stg_Sales_Classified ─► Fact_Sales

Fact_Sales ─┬─► SnapshotDate ─┐
            ├─────────────────┴─► Dim_Customer
            └─► Dim_Date

Dim_CohortAge   (standalone: list 0..12)
```

## 2. Power Query (M)

The `Src_*`, `Stg_*` and `SnapshotDate` queries are intermediate and are not loaded into the model. Only `Fact_Sales`, `Dim_Customer`, `Dim_Date` and `Dim_CohortAge` are loaded.

> **Note:** the two source queries point to an absolute path on the author's machine. When opening the `.pbix` elsewhere, update the path in `Src_2009_2010` and `Src_2010_2011` (or use *Transform data → Data source settings → Change Source*).

### 2.1 `Src_2009_2010`

Reads the `Year 2009-2010` sheet of `online_retail_II.xlsx`, promotes headers, sets data types and renames `Customer ID` to `CustomerID`.

```powerquery
let
  Source = Excel.Workbook(File.Contents("D:\Data Analyst\Project\OnlineRetail\powerbi-rfm-cohort-retail-main\online_retail_II.xlsx"), null, true),
  #"Navigation 1" = Source{[Item = "Year 2009-2010", Kind = "Sheet"]}[Data],
  #"Promoted headers" = Table.PromoteHeaders(#"Navigation 1", [PromoteAllScalars = true]),
  #"Changed column type" = Table.TransformColumnTypes(#"Promoted headers", {{"Description", type text}, {"Quantity", Int64.Type}, {"InvoiceDate", type datetime}, {"Price", type number}, {"Customer ID", Int64.Type}, {"Country", type text}}),
    #"Renamed Columns" = Table.RenameColumns(#"Changed column type",{{"Customer ID", "CustomerID"}})
in
  #"Renamed Columns"
```

### 2.2 `Src_2010_2011`

Same as `Src_2009_2010`, for the `Year 2010-2011` sheet.

```powerquery
let
  Source = Excel.Workbook(File.Contents("D:\Data Analyst\Project\OnlineRetail\powerbi-rfm-cohort-retail-main\online_retail_II.xlsx"), null, true),
  #"Navigation 1" = Source{[Item = "Year 2010-2011", Kind = "Sheet"]}[Data],
  #"Promoted headers" = Table.PromoteHeaders(#"Navigation 1", [PromoteAllScalars = true]),
  #"Changed column type" = Table.TransformColumnTypes(#"Promoted headers", {{"Description", type text}, {"Quantity", Int64.Type}, {"InvoiceDate", type datetime}, {"Price", type number}, {"Customer ID", Int64.Type}, {"Country", type text}}),
    #"Renamed Columns" = Table.RenameColumns(#"Changed column type",{{"Customer ID", "CustomerID"}})
in
  #"Renamed Columns"
```

### 2.3 `Stg_Sales_Raw`

Appends both sheets into one table.

```powerquery
let
    Source = Table.Combine({Src_2009_2010, Src_2010_2011})
in
    Source
```

### 2.4 `Stg_Sales_Clean`

Cleans transactions:

- removes cancellation invoices (`Invoice` starting with `C`);
- keeps rows with `Quantity > 0` and `Price > 0`;
- removes rows without a `CustomerID`;
- removes extreme quantities (`Quantity >= 50000`);
- adds `InvoiceDay` (date without time) and `Revenue = Quantity × Price`.

```powerquery
let
    Source = Stg_Sales_Raw,
    #"Changed Type" = Table.TransformColumnTypes(Source,{{"Invoice", type text}, {"StockCode", type text}, {"InvoiceDate", type datetime}, {"Price", Currency.Type}, {"CustomerID", type text}, {"Quantity", Int64.Type}}),
    NotCancelled = Table.SelectRows(#"Changed Type", each not Text.StartsWith([Invoice], "C")),
    PositiveQuantity = Table.SelectRows(NotCancelled, each [Quantity] > 0),
    PositivePrice = Table.SelectRows(PositiveQuantity, each [Price] > 0),
    ValidCustomer = Table.SelectRows(PositivePrice, each ([CustomerID] <> null)),
    NoExtremeQuantity = Table.SelectRows(ValidCustomer, each [Quantity] < 50000),
    #"Inserted Date" = Table.AddColumn(NoExtremeQuantity, "Date", each DateTime.Date([InvoiceDate]), type date),
    #"Renamed Columns" = Table.RenameColumns(#"Inserted Date",{{"Date", "InvoiceDay"}}),
    #"Changed Type1" = Table.TransformColumnTypes(#"Renamed Columns",{{"InvoiceDay", type date}}),
    #"Added Custom" = Table.AddColumn(#"Changed Type1", "Revenue", each [Quantity] * [Price]),
    #"Changed Type2" = Table.TransformColumnTypes(#"Added Custom",{{"Revenue", Currency.Type}})
in
    #"Changed Type2"
```

### 2.5 `Stg_Sales_Dedup`

Removes exact duplicates across the eight source columns.

```powerquery
let
    Source = Stg_Sales_Clean,
    #"Removed Duplicates" = Table.Distinct(Source, {"Invoice", "StockCode", "Description", "Quantity", "InvoiceDate", "Price", "Country", "CustomerID"})
in
    #"Removed Duplicates"
```

### 2.6 `Stg_Sales_Classified`

Adds an `IsProduct` flag: `TRUE` when `StockCode` has at least 5 characters and the first 5 are digits. This separates merchandise from non-product codes such as fees and manual adjustments.

```powerquery
let
    Stg_Sales_Classified = Stg_Sales_Dedup,
    #"Added Custom" = Table.AddColumn(Stg_Sales_Classified, "IsProduct", each let
    Code = if [StockCode] = null then ""
           else Text.Upper(Text.Trim(Text.From([StockCode]))),
    First5 = Text.Start(Code, 5)
in
    Text.Length(Code) >= 5
    and Text.Length(Text.Select(First5, {"0".."9"})) = 5),
    #"Changed Type" = Table.TransformColumnTypes(#"Added Custom",{{"IsProduct", type logical}})
in
    #"Changed Type"
```

### 2.7 `Fact_Sales`

Fact table: keeps rows where `IsProduct = true`, then drops the flag.

```powerquery
let
    Source = Stg_Sales_Classified,
    #"Filtered Rows" = Table.SelectRows(Source, each ([IsProduct] = true)),
    #"Removed Columns" = Table.RemoveColumns(#"Filtered Rows",{"IsProduct"})
in
    #"Removed Columns"
```

### 2.8 `SnapshotDate`

Reference date for Recency: the last transaction date in `Fact_Sales` plus one day.

```powerquery
let
    Source = Date.AddDays(List.Max(Fact_Sales[InvoiceDay]), 1)
in
    Source
```

### 2.9 `Dim_Customer`

Groups `Fact_Sales` by `CustomerID`:

- `FirstPurchaseDate`, `LastPurchaseDate`: first and last observed purchase;
- `Frequency`: number of distinct invoices;
- `Monetary`: total revenue;
- `CountryLatest`: country of the most recent transaction;
- `Recency`: days from `LastPurchaseDate` to `SnapshotDate`;
- `CohortMonth`: month of first purchase, formatted `yyyy-MM`.

```powerquery
let
    Source = Fact_Sales,
    #"Grouped Rows" = let
    Source = Fact_Sales,
    Grouped = Table.Group(Source, {"CustomerID"}, {
        {"FirstPurchaseDate", each List.Min([InvoiceDay]), type date},
        {"LastPurchaseDate",  each List.Max([InvoiceDay]), type date},
        {"Frequency", each List.Count(List.Distinct([Invoice])), Int64.Type},
        {"Monetary",  each List.Sum([Revenue]), Currency.Type},
        {"CountryLatest", each
            Table.Sort(_, {{"InvoiceDate", Order.Descending},
                           {"Invoice", Order.Descending}}){0}[Country], type text}
    })
in
    Grouped,
    #"Added Custom" = Table.AddColumn(#"Grouped Rows", "Recency", each Duration.Days(SnapshotDate - [LastPurchaseDate])),
    #"Changed Type" = Table.TransformColumnTypes(#"Added Custom",{{"Recency", Int64.Type}}),
    #"Added Custom1" = Table.AddColumn(#"Changed Type", "CohortMonth", each Date.ToText([FirstPurchaseDate], "yyyy-MM", "en-US")),
    #"Changed Type1" = Table.TransformColumnTypes(#"Added Custom1",{{"CohortMonth", type text}})
in
    #"Changed Type1"
```

### 2.10 `Dim_Date`

Calendar covering every year with transactions. `Period12M` labels the two comparison periods: **P1** = Dec 2009–Nov 2010, **P2** = Dec 2010–Nov 2011; other dates are labelled `Ngoài kỳ so sánh` ("outside comparison periods").

```powerquery
let
    StartDate = #date(Date.Year(List.Min(Fact_Sales[InvoiceDay])), 1, 1),
    EndDate   = #date(Date.Year(List.Max(Fact_Sales[InvoiceDay])), 12, 31),
    DateList  = List.Dates(StartDate, Duration.Days(EndDate - StartDate) + 1,
                           #duration(1, 0, 0, 0)),
    ToTable   = Table.FromList(DateList, Splitter.SplitByNothing(), {"Date"}),
    Typed     = Table.TransformColumnTypes(ToTable, {{"Date", type date}}),
    AddYear   = Table.AddColumn(Typed, "Year", each Date.Year([Date]), Int64.Type),
    AddMonthNo = Table.AddColumn(AddYear, "MonthNo", each Date.Month([Date]), Int64.Type),
    AddMonth  = Table.AddColumn(AddMonthNo, "Month",
                    each Date.ToText([Date], "MMM", "en-US"), type text),
    AddYearMonth = Table.AddColumn(AddMonth, "YearMonth",
                    each Date.ToText([Date], "yyyy-MM", "en-US"), type text),
    AddPeriod = Table.AddColumn(AddYearMonth, "Period12M", each
                    if [Date] >= #date(2009,12,1) and [Date] <= #date(2010,11,30) then "P1: 12/2009-11/2010"
                    else if [Date] >= #date(2010,12,1) and [Date] <= #date(2011,11,30) then "P2: 12/2010-11/2011"
                    else "Ngoài kỳ so sánh", type text)
in
    AddPeriod
```

### 2.11 `Dim_CohortAge`

List of month offsets since first purchase (`MonthOffset` = 0…12), used as the column axis of the cohort matrix.

```powerquery
let
    T = Table.FromList({0..12}, Splitter.SplitByNothing(), {"MonthOffset"}),
    Typed = Table.TransformColumnTypes(T, {{"MonthOffset", Int64.Type}})
in
    Typed
```

## 3. Calculated columns (DAX)

### 3.1 `*_Measure` table

Empty calculated table used only to hold measures.

```dax
*_Measure = Row("Column", BLANK())
```

### 3.2 `Fact_Sales[CohortIndex]`

Calendar months between the customer's first purchase month and the transaction month: 0 is the first month, 1 the next, and so on.

```dax
CohortIndex =
DATEDIFF (
    RELATED ( Dim_Customer[FirstPurchaseDate] ),
    Fact_Sales[InvoiceDay],
    MONTH
)
```

### 3.3 `Fact_Sales[Market Group]`

Market split: `UK` for United Kingdom, `International` for all other countries.

```dax
Market Group =
IF ( Fact_Sales[Country] = "United Kingdom", "UK", "International" )
```

### 3.4 `Dim_Customer[R_Score]`

Recency score 1–5 by quintile. Lower Recency (more recent purchase) gives a higher score.

```dax
R_Score =
VAR r = Dim_Customer[Recency]
RETURN
    SWITCH (
        TRUE (),
        r <= PERCENTILE.INC ( Dim_Customer[Recency], 0.2 ), 5,
        r <= PERCENTILE.INC ( Dim_Customer[Recency], 0.4 ), 4,
        r <= PERCENTILE.INC ( Dim_Customer[Recency], 0.6 ), 3,
        r <= PERCENTILE.INC ( Dim_Customer[Recency], 0.8 ), 2,
        1
    )
```

### 3.5 `Dim_Customer[F_Score]`

Frequency score 1–5 by quintile. More orders give a higher score.

```dax
F_Score =
VAR f = Dim_Customer[Frequency]
RETURN
    SWITCH (
        TRUE (),
        f <= PERCENTILE.INC ( Dim_Customer[Frequency], 0.2 ), 1,
        f <= PERCENTILE.INC ( Dim_Customer[Frequency], 0.4 ), 2,
        f <= PERCENTILE.INC ( Dim_Customer[Frequency], 0.6 ), 3,
        f <= PERCENTILE.INC ( Dim_Customer[Frequency], 0.8 ), 4,
        5
    )
```

### 3.6 `Dim_Customer[M_Score]`

Monetary score 1–5 by quintile. Higher spend gives a higher score.

```dax
M_Score =
VAR m = Dim_Customer[Monetary]
RETURN
    SWITCH (
        TRUE (),
        m <= PERCENTILE.INC ( Dim_Customer[Monetary], 0.2 ), 1,
        m <= PERCENTILE.INC ( Dim_Customer[Monetary], 0.4 ), 2,
        m <= PERCENTILE.INC ( Dim_Customer[Monetary], 0.6 ), 3,
        m <= PERCENTILE.INC ( Dim_Customer[Monetary], 0.8 ), 4,
        5
    )
```

### 3.7 `Dim_Customer[Segment]`

Customer segment based on `R_Score` and `F_Score`. Rules are evaluated top to bottom; the first match wins:

| Rule | Segment |
|---|---|
| R ≥ 4 and F ≥ 4 | Champions |
| R ≥ 3 and F ≥ 3 | Loyal |
| R ≥ 4 and F ≤ 2 | Recent |
| R ≤ 2 and F ≥ 3 | At Risk |
| R ≤ 2 and F ≤ 2 | Lost |
| All remaining | Need Attention |

```dax
Segment =
VAR R = Dim_Customer[R_Score]
VAR F = Dim_Customer[F_Score]
RETURN
    SWITCH (
        TRUE (),
        R >= 4 && F >= 4, "Champions",
        R >= 3 && F >= 3, "Loyal",
        R >= 4 && F <= 2, "Recent",
        R <= 2 && F >= 3, "At Risk",
        R <= 2 && F <= 2, "Lost",
        "Need Attention"
    )
```

### 3.8 `Dim_Customer[SegmentOrder]`

Sort order for segments in visuals, using the same rules as `Segment`: Champions = 1, Loyal = 2, Recent = 3, Need Attention = 4, At Risk = 5, Lost = 6.

```dax
SegmentOrder =
SWITCH ( TRUE (), Dim_Customer[R_Score] >= 4 && Dim_Customer[F_Score] >= 4, 1, Dim_Customer[R_Score] >= 3 && Dim_Customer[F_Score] >= 3, 2, Dim_Customer[R_Score] >= 4 && Dim_Customer[F_Score] <= 2, 3, Dim_Customer[R_Score] <= 2 && Dim_Customer[F_Score] >= 3, 5, Dim_Customer[R_Score] <= 2 && Dim_Customer[F_Score] <= 2, 6, 4 )
```

## 4. Measures (DAX)

All measures live in the `*_Measure` table, grouped by display folder. *Format* is the format string set in the model.

### 4.1 Business Performance

| Measure | Format | Description |
|---|---|---|
| `M_TotalRevenue` | `"£"#,0.00;-"£"#,0.00;"£"#,0.00` | Total product revenue. |
| `M_TotalOrders` | `#,0` | Number of distinct invoices. |
| `M_TotalCustomers` | `#,0` | Number of distinct customers with transactions. |
| `M_AvgOrderValue` | `"£"#,0.00;-"£"#,0.00;"£"#,0.00` | Average order value (AOV) = revenue / orders. |
| `M_OrdersPerCustomer` | `0.00` | Average number of orders per customer. |
| `M_UKRevenueShare%` | `0.0%` | United Kingdom revenue as a share of revenue across all countries (ignores the Country filter). |

#### `M_TotalRevenue`

```dax
M_TotalRevenue =
SUM ( Fact_Sales[Revenue] )
```

#### `M_TotalOrders`

```dax
M_TotalOrders =
DISTINCTCOUNT(Fact_Sales[Invoice])
```

#### `M_TotalCustomers`

```dax
M_TotalCustomers =
DISTINCTCOUNT(Fact_Sales[CustomerID])
```

#### `M_AvgOrderValue`

```dax
M_AvgOrderValue =
divide([M_TotalRevenue], [M_TotalOrders], 0)
```

#### `M_OrdersPerCustomer`

```dax
M_OrdersPerCustomer =
divide([M_TotalOrders],[M_TotalCustomers], 0)
```

#### `M_UKRevenueShare%`

```dax
M_UKRevenueShare% =
DIVIDE ( CALCULATE ( [M_TotalRevenue], Fact_Sales[Country] = "United Kingdom" ), CALCULATE ( [M_TotalRevenue], REMOVEFILTERS ( Fact_Sales[Country] ) ) )
```

### 4.2 Revenue Comparison

Compares two 12-month periods, **P1** (Dec 2009–Nov 2010) and **P2** (Dec 2010–Nov 2011). `REMOVEFILTERS(Dim_Date)` keeps these measures independent of date slicers. Each metric has a P1 value, a P2 value and a % change = (P2 − P1) / P1.

| Measure | Format | Description |
|---|---|---|
| `M_RevenueP1` | `"£"#,0.00;-"£"#,0.00;"£"#,0.00` | Revenue in P1. |
| `M_RevenueP2` | `"£"#,0.00;-"£"#,0.00;"£"#,0.00` | Revenue in P2. |
| `M_RevenueChange%` | `+0.0%;-0.0%;0.0%` | Revenue change, P2 vs P1. |
| `M_CustomerP1` | `0` | Customers in P1. |
| `M_CustomerP2` | `0` | Customers in P2. |
| `M_CustomerChange%` | `+0.0%;-0.0%;0.0%` | Customer change, P2 vs P1. |
| `M_OrdersPerCustomerP1` | — | Orders per customer in P1. |
| `M_OrdersPerCustomerP2` | — | Orders per customer in P2. |
| `M_OrdersPerCustomerChange%` | `+0.0%;-0.0%;0.0%` | Orders-per-customer change, P2 vs P1. |
| `M_AOVP1` | `"£"#,0.00;-"£"#,0.00;"£"#,0.00` | AOV in P1. |
| `M_AOVP2` | `"£"#,0.00;-"£"#,0.00;"£"#,0.00` | AOV in P2. |
| `M_AOVChange%` | `+0.0%;-0.0%;0.0%` | AOV change, P2 vs P1. |

#### `M_RevenueP1`

```dax
M_RevenueP1 =
CALCULATE([M_TotalRevenue], REMOVEFILTERS(Dim_Date), Dim_Date[Period12M] = "P1: 12/2009-11/2010")
```

#### `M_RevenueP2`

```dax
M_RevenueP2 =
CALCULATE([M_TotalRevenue], REMOVEFILTERS(Dim_Date), Dim_Date[Period12M] = "P2: 12/2010-11/2011")
```

#### `M_RevenueChange%`

```dax
M_RevenueChange% =
divide([M_RevenueP2] - [M_RevenueP1],[M_RevenueP1],0)
```

#### `M_CustomerP1`

```dax
M_CustomerP1 =
CALCULATE([M_TotalCustomers],REMOVEFILTERS(Dim_Date), Dim_Date[Period12M] = "P1: 12/2009-11/2010")
```

#### `M_CustomerP2`

```dax
M_CustomerP2 =
CALCULATE([M_TotalCustomers],REMOVEFILTERS(Dim_Date), Dim_Date[Period12M] = "P2: 12/2010-11/2011")
```

#### `M_CustomerChange%`

```dax
M_CustomerChange% =
divide([M_CustomerP2] - [M_CustomerP1], [M_CustomerP1],0)
```

#### `M_OrdersPerCustomerP1`

```dax
M_OrdersPerCustomerP1 =
CALCULATE([M_OrdersPerCustomer],REMOVEFILTERS(Dim_Date), Dim_Date[Period12M] = "P1: 12/2009-11/2010" )
```

#### `M_OrdersPerCustomerP2`

```dax
M_OrdersPerCustomerP2 =
CALCULATE([M_OrdersPerCustomer],REMOVEFILTERS(Dim_Date), Dim_Date[Period12M] = "P2: 12/2010-11/2011" )
```

#### `M_OrdersPerCustomerChange%`

```dax
M_OrdersPerCustomerChange% =
DIVIDE ([M_OrdersPerCustomerP2] - [M_OrdersPerCustomerP1], [M_OrdersPerCustomerP1])
```

#### `M_AOVP1`

```dax
M_AOVP1 =
CALCULATE ( [M_AvgOrderValue], REMOVEFILTERS ( Dim_Date ), Dim_Date[Period12M] = "P1: 12/2009-11/2010" )
```

#### `M_AOVP2`

```dax
M_AOVP2 =
CALCULATE ( [M_AvgOrderValue], REMOVEFILTERS ( Dim_Date ), Dim_Date[Period12M] = "P2: 12/2010-11/2011" )
```

#### `M_AOVChange%`

```dax
M_AOVChange% =
DIVIDE ( [M_AOVP2] - [M_AOVP1], [M_AOVP1] )
```

### 4.3 RFM Analytics

| Measure | Format | Description |
|---|---|---|
| `M_AtRiskCustomers` | `#,0` | Customers in the At Risk segment. `KEEPFILTERS` respects any segment filter already applied. |
| `M_AtRiskHistoricalValue` | `"£"#,0.00;-"£"#,0.00;"£"#,0.00` | Total historical revenue (`Monetary`) of At Risk customers. |
| `M_AvgFrequency` | `0.00` | Average number of orders per customer, from `Dim_Customer`. |
| `M_AvgMonetary` | `"£"#,0.00;-"£"#,0.00;"£"#,0.00` | Average spend per customer. |
| `M_AvgRecency` | `0.0` | Average days since last purchase. |
| `M_RepeatCustomerRate` | `0.0%;-0.0%;0.0%` | Share of customers with two or more invoices. |
| `M_Customer%` | `0.0%` | Segment's share of customers (the denominator removes filters on `Segment` and `SegmentOrder`). |
| `M_Revenue%` | `0.0%` | Segment's share of revenue. |

#### `M_AtRiskCustomers`

```dax
M_AtRiskCustomers =
CALCULATE(COUNTROWS(Dim_Customer), KEEPFILTERS(Dim_Customer[Segment] = "At Risk"))
```

#### `M_AtRiskHistoricalValue`

```dax
M_AtRiskHistoricalValue =
CALCULATE ( SUM ( Dim_Customer[Monetary] ), Dim_Customer[Segment] = "At Risk" )
```

#### `M_AvgFrequency`

```dax
M_AvgFrequency =
AVERAGE ( Dim_Customer[Frequency] )
```

#### `M_AvgMonetary`

```dax
M_AvgMonetary =
AVERAGE ( Dim_Customer[Monetary] )
```

#### `M_AvgRecency`

```dax
M_AvgRecency =
AVERAGE ( Dim_Customer[Recency] )
```

#### `M_RepeatCustomerRate`

```dax
M_RepeatCustomerRate =
DIVIDE (
    COUNTROWS ( FILTER ( Dim_Customer, Dim_Customer[Frequency] >= 2 ) ),
    COUNTROWS ( Dim_Customer )
)
```

#### `M_Customer%`

```dax
M_Customer% =
DIVIDE ( [M_TotalCustomers], CALCULATE ( [M_TotalCustomers], REMOVEFILTERS ( Dim_Customer[Segment], Dim_Customer[SegmentOrder] ) ) )
```

#### `M_Revenue%`

```dax
M_Revenue% =
DIVIDE ( [M_TotalRevenue], CALCULATE ( [M_TotalRevenue], REMOVEFILTERS ( Dim_Customer[Segment], Dim_Customer[SegmentOrder] ) ) )
```

### 4.4 Cohort Analytics

A cohort is the group of customers sharing the same first-purchase month (`CohortMonth`). `n` is the `MonthOffset` from `Dim_CohortAge`. To avoid understating retention, a cohort is counted only once **month n has been fully observed**, i.e. month n ends before the month containing the last transaction, which may be incomplete.

| Measure | Format | Description |
|---|---|---|
| `M_CohortEligibleCustomers` | `#,0` | Customers in cohorts eligible for observation at month n (denominator). |
| `M_CohortActiveCustomers` | `#,0` | Within eligible cohorts, customers who purchased in month n (`CohortIndex = n`) (numerator). |
| `M_Retention%` | `0.0%` | Retention rate = active customers / eligible customers. |
| `M_RetentionM1` | `0.00%` | Retention at month 1. |
| `M_RetentionM3` | `0.00%` | Retention at month 3. |
| `M_RetentionM6` | `0.00%` | Retention at month 6. |
| `M_RetentionM12` | `0.00%` | Retention at month 12. |

#### `M_CohortEligibleCustomers`

```dax
M_CohortEligibleCustomers =
VAR n = SELECTEDVALUE ( Dim_CohortAge[MonthOffset] )
VAR LastSeen =
    CALCULATE (
        MAX ( Fact_Sales[InvoiceDay] ),
        REMOVEFILTERS ( Fact_Sales ),
        REMOVEFILTERS ( Dim_Customer ),
        REMOVEFILTERS ( Dim_Date )
    )
VAR LastFullMonthStart = DATE ( YEAR ( LastSeen ), MONTH ( LastSeen ), 1 )
RETURN
    IF (
        ISBLANK ( n ),
        BLANK (),
        SUMX (
            FILTER (
                VALUES ( Dim_Customer[CohortMonth] ),
                VAR StartMonth =
                    DATE (
                        VALUE ( LEFT ( Dim_Customer[CohortMonth], 4 ) ),
                        VALUE ( RIGHT ( Dim_Customer[CohortMonth], 2 ) ),
                        1
                    )
                RETURN EDATE ( StartMonth, n + 1 ) <= LastFullMonthStart
            ),
            CALCULATE ( COUNTROWS ( Dim_Customer ) )
        )
    )
```

#### `M_CohortActiveCustomers`

```dax
M_CohortActiveCustomers =
VAR n = SELECTEDVALUE ( Dim_CohortAge[MonthOffset] )
VAR LastSeen =
    CALCULATE (
        MAX ( Fact_Sales[InvoiceDay] ),
        REMOVEFILTERS ( Fact_Sales ),
        REMOVEFILTERS ( Dim_Customer ),
        REMOVEFILTERS ( Dim_Date )
    )
VAR LastFullMonthStart = DATE ( YEAR ( LastSeen ), MONTH ( LastSeen ), 1 )
RETURN
    IF (
        ISBLANK ( n ),
        BLANK (),
        SUMX (
            FILTER (
                VALUES ( Dim_Customer[CohortMonth] ),
                VAR StartMonth =
                    DATE (
                        VALUE ( LEFT ( Dim_Customer[CohortMonth], 4 ) ),
                        VALUE ( RIGHT ( Dim_Customer[CohortMonth], 2 ) ),
                        1
                    )
                RETURN EDATE ( StartMonth, n + 1 ) <= LastFullMonthStart
            ),
            CALCULATE (
                COALESCE ( [M_TotalCustomers], 0 ),
                REMOVEFILTERS ( Dim_Date ),
                Fact_Sales[CohortIndex] = n
            )
        )
    )
```

#### `M_Retention%`

```dax
M_Retention% =
DIVIDE ( [M_CohortActiveCustomers], [M_CohortEligibleCustomers])
```

#### `M_RetentionM1`

```dax
M_RetentionM1 =
CALCULATE ( [M_Retention%], REMOVEFILTERS ( Dim_CohortAge ), Dim_CohortAge[MonthOffset] = 1 )
```

#### `M_RetentionM3`

```dax
M_RetentionM3 =
CALCULATE ( [M_Retention%], REMOVEFILTERS ( Dim_CohortAge ), Dim_CohortAge[MonthOffset] = 3 )
```

#### `M_RetentionM6`

```dax
M_RetentionM6 =
CALCULATE ( [M_Retention%], REMOVEFILTERS ( Dim_CohortAge ), Dim_CohortAge[MonthOffset] = 6 )
```

#### `M_RetentionM12`

```dax
M_RetentionM12 =
CALCULATE ( [M_Retention%], REMOVEFILTERS ( Dim_CohortAge ), Dim_CohortAge[MonthOffset] = 12 )
```

### 4.5 Customer Detail

Used on the *Customer Detail* drill-through page; these measures follow the currently filtered customers.

| Measure | Format | Description |
|---|---|---|
| `M_SelectedCustomers` | `#,0` | Customers in the current filter context. |
| `M_SelectedHistoricalRevenue` | `"£"#,0.00;-"£"#,0.00;"£"#,0.00` | Total historical revenue of the selected customers. |
| `M_SelectedHigh-valueAtRisk` | `#,0` | At Risk customers with high spend (`M_Score ≥ 4`) in the selection; returns 0 instead of blank. |
| `M_SelectedSegment` | — | Label for the selected segment: the segment name, `Multiple Segments` or `All Segments`. |

#### `M_SelectedCustomers`

```dax
M_SelectedCustomers =
COUNTROWS ( Dim_Customer )
```

#### `M_SelectedHistoricalRevenue`

```dax
M_SelectedHistoricalRevenue =
SUM ( Dim_Customer[Monetary] )
```

#### `M_SelectedHigh-valueAtRisk`

```dax
M_SelectedHigh-valueAtRisk =
COALESCE ( CALCULATE ( [M_SelectedCustomers], KEEPFILTERS ( Dim_Customer[Segment] = "At Risk" ), KEEPFILTERS ( Dim_Customer[M_Score] >= 4 ) ), 0 )
```

#### `M_SelectedSegment`

```dax
M_SelectedSegment =
SWITCH (
    TRUE(),
    HASONEVALUE ( Dim_Customer[Segment] ),
        SELECTEDVALUE ( Dim_Customer[Segment] ),
    ISFILTERED ( Dim_Customer[Segment] ),
        "Multiple Segments",
    "All Segments"
)
```
