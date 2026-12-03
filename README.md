# Merchant Performance & Revenue Analytics Dashboard

End-to-end analytics project on merchant acquisition, revenue performance,
and churn: PostgreSQL schema → SQL analysis layer → Looker Studio dashboard.

**Status:** Completed [Month Year] · **Type:** Solo project
**Live dashboard:** [Looker Studio public link — see note below]

---

## ⚠️ About the data

This project uses a **synthetic dataset** I generated (`schema_and_seed.sql`):
50 merchants and ~500 payment transactions across [N] months. It was built
to practise the full analytics workflow on a realistic schema, not to produce
market findings. All figures below are properties of this simulated dataset.

Because of the volume, monthly churn rates on small cohorts are volatile —
I treat churn as directional here, not statistically robust. A real
engagement would need 12+ months of transaction history before churn
reporting was decision-grade.

---

## The business questions

1. Which acquisition channels produce the most revenue per active merchant,
   and does the highest-volume channel also produce the best-quality merchants?
2. How much revenue is leaking through refunds, chargebacks, and merchants
   marked Active that have stopped transacting?
3. How concentrated is revenue in the top merchants — and what's the exposure
   if the largest one churns?
4. Is the merchant base growing net of churn, month over month?

---

## Key findings

> Replace every number below with actual output from your queries.

- **Channel economics diverge sharply from channel volume.** [Channel X] drove
  [N]% of acquired merchants but only [N]% of net revenue, with revenue per
  active merchant of [€N] versus [€N] for [Channel Y]. The highest-volume
  channel was the *lowest*-yield one.
- **Revenue leakage was [N]% of gross revenue**, concentrated in [N] merchants
  with refund rates above 15%. [N] merchants held Active status with no
  transaction in [N]+ days — a reporting-integrity problem, not just a
  revenue problem.
- **Concentration risk is material.** The top [N] merchants represented [N]%
  of net revenue; loss of the single largest would reduce MRR by [N]%.
- **Net merchant growth was [positive/negative]** over the period: [N]
  acquired against [N] churned, with churn front-loaded in the [Month]
  acquisition cohort.

---

## Sample queries

**Channel yield ranking** — CTE for per-merchant aggregation, window function
for share of total:

```sql
WITH channel_revenue AS (
    SELECT
        m.channel,
        COUNT(DISTINCT m.merchant_id)                        AS active_merchants,
        SUM(t.amount - COALESCE(t.refund_amount, 0))         AS net_revenue
    FROM merchants m
    JOIN transactions t ON t.merchant_id = m.merchant_id
    WHERE m.status = 'active'
      AND t.created_at >= CURRENT_DATE - INTERVAL '12 months'
    GROUP BY m.channel
)
SELECT
    channel,
    active_merchants,
    net_revenue,
    ROUND(net_revenue / NULLIF(active_merchants, 0), 2)      AS revenue_per_merchant,
    ROUND(100.0 * net_revenue / SUM(net_revenue) OVER (), 1) AS pct_of_total_revenue,
    RANK() OVER (ORDER BY net_revenue DESC)                  AS revenue_rank
FROM channel_revenue
ORDER BY revenue_rank;
```

**Revenue leakage flags** — merchants exceeding a refund threshold or
silently inactive:

```sql
SELECT
    m.merchant_id,
    m.channel,
    SUM(t.amount)                                        AS gross,
    SUM(COALESCE(t.refund_amount, 0))                    AS refunds,
    ROUND(100.0 * SUM(COALESCE(t.refund_amount, 0))
          / NULLIF(SUM(t.amount), 0), 1)                 AS refund_rate_pct,
    MAX(t.created_at)                                    AS last_transaction
FROM merchants m
JOIN transactions t ON t.merchant_id = m.merchant_id
GROUP BY m.merchant_id, m.channel
HAVING SUM(COALESCE(t.refund_amount, 0)) / NULLIF(SUM(t.amount), 0) > 0.15
    OR MAX(t.created_at) < CURRENT_DATE - INTERVAL '90 days'
ORDER BY refund_rate_pct DESC;
```

Full query set: [`analytical_queries.sql`](analytical_queries.sql)

---

## Dashboard

[Looker Studio — public link]

| Page | Contents |
|---|---|
| Overview | MRR, net revenue, commission payout, MoM growth |
| Channel performance | Revenue share, revenue per merchant, channel ranking |
| Churn & retention | Cumulative churn, net merchant growth, cohort view |
| Revenue quality | Refund rate, chargeback incidents, leakage flags |

![Dashboard overview](screenshots/dashboard_overview.png)
![Channel performance](screenshots/channel_performance.png)

---

## Architecture

```
Supabase (PostgreSQL)  →  SQL analysis layer  →  Looker Studio
   storage + schema         CTEs, window fns       dashboard + KPIs
```

**Schema:** `merchants` (profile, channel, status, cohort date) and
`transactions` (amount, commission, refunds, chargebacks, timestamps).
One-to-many with enforced foreign keys; indexed on `channel`, `status`,
and transaction dates.

---

## Skills demonstrated

- **SQL** — multi-CTE pipelines, `RANK()`/`SUM() OVER()`, conditional
  aggregation, `HAVING`-based anomaly flags, `NULLIF` guards against
  divide-by-zero
- **Data modelling** — relational schema design, referential integrity,
  indexing for query performance
- **BI & storytelling** — KPI definition, multi-page dashboard structure,
  written interpretation of each metric
- **Data quality** — identifying status-vs-activity mismatches and
  quantifying leakage

---

## Limitations & next steps

- Synthetic, low-volume data — findings are illustrative, not market evidence.
- Churn is computed on monthly snapshots; a real build would use event-based
  activity definitions and a longer history.
- Next: incremental refresh instead of full reseed, and a dbt layer to move
  transformation logic out of ad-hoc queries.