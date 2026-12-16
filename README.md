# Merchant Performance & Revenue Analytics

SQL analytics project simulating a payments platform: 50 merchants,
500+ transactions (payments, refunds, chargebacks), 16 months of data.

**Stack:** PostgreSQL · SQL (window functions, CTEs, FILTER) · [your dashboard tool]

## Business Problem

A payments platform needs to understand:
- Is payment volume growing, and what is the platform's **net take rate** after refunds/chargebacks?
- Which acquisition channels produce the highest-value, most-retained merchants?
- How is merchant churn trending month over month?
- How concentrated is revenue, and which merchants show risk signals?
- Which merchants should retention/upsell teams prioritize?

## Schema

Two tables:

| Table | Key columns | Notes |
|---|---|---|
| `merchants` | id, name, channel, status, signup_date, **churned_at** | Status constrained to Active/Churned/Suspended; churn date is an event timestamp, not a flag |
| `transactions` | id, merchant_id, transaction_date, amount, commission_rate, transaction_type | Types: payment, refund, chargeback |

**Design choice:** `churned_at` is a timestamp, not just a status flag.
This lets churn be analyzed *when it happened* (month-over-month) rather
than only *whether it happened* (lifetime). A status flag alone caused
"time-travel churn" in v1 — a merchant who left in April appeared
churned in January. The timestamp fixes that.

## Queries

| File | Business question |
|---|---|
| `analytical_queries.sql` Q1 | Monthly GPV, net commission revenue, gross/net take rate |
| Q2 | Channel performance — lifetime revenue, churn, signup velocity |
| Q3 | Monthly churn rate and net merchant growth (uses `churned_at`) |
| Q4 | Top-20 merchants and revenue concentration (Pareto) |
| Q5 | Revenue leakage and merchant health flags |
| `cohort_retention.sql` | Signup-cohort retention curves |
| `merchant_segmentation.sql` | RFM segmentation (Champions, At Risk, Lost…) |
| `kpi_summary.sql` | Single-row executive dashboard |
| `data_quality_checks.sql` | 12 assertions that must pass before analysis |

## How to Run

```bash
psql -d your_db -f schema_and_seed.sql
psql -d your_db -f data_quality_checks.sql   # expect 0 violations
psql -d your_db -f analytical_queries.sql
psql -d your_db -f cohort_retention.sql
psql -d your_db -f merchant_segmentation.sql
psql -d your_db -f kpi_summary.sql