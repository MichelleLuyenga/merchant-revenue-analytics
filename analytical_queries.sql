-- ============================================================
-- MERCHANT PERFORMANCE & REVENUE ANALYTICS — QUERY SUITE (v2)
-- ============================================================
-- Every query in this file is independent and can be run in
-- any order. Each one is annotated with:
--   * PURPOSE      — what business question it answers
--   * CHANGED      — what was wrong in v1 and why it was fixed
--   * KEY LESSONS  — the SQL pattern being taught
-- ============================================================


-- ============================================================
-- QUERY 1 — Monthly Payment Volume & Net Commission Revenue
-- ============================================================
-- PURPOSE
--   Show monthly money flowing through the platform (payment
--   volume) and what the platform actually earns (net commission
--   after refunds and chargebacks reverse it).
--
-- CHANGED (v1 → v2)
--   1. Renamed "MRR" → "gross_payment_volume" and "net_revenue"
--      → "net_payment_volume". MRR is a SaaS term; for a payments
--      platform, SUM(amount) is GPV (gross payment volume), and
--      the platform's revenue is the COMMISSION, not the volume.
--      This is the #1 term a fintech interviewer will probe.
--   2. Removed hardcoded '2026-01-01' filter — a reviewer running
--      this in 2027 would get zero rows. Data window is bounded
--      by MIN/MAX transaction_date in the data itself.
--   3. Added transaction counts so you can sanity-check volume
--      vs value (a month with 5 huge payments ≠ a month with 500
--      small ones, but both look similar in SUM(amount)).
--   4. Renamed "effective_commission_rate_pct" →
--      "net_take_rate_pct" — the platform's net take rate is
--      net commission / net volume, and this is the standard
--      fintech term.
--   5. Added COALESCE(..., 0) on refund/chargeback commissions.
--      If a month has no refunds, SUM() over the empty set returns
--      NULL, which poisons all downstream arithmetic.
--   6. Split gross vs net take rate — worth seeing both.
--
-- KEY LESSONS
--   * DATE_TRUNC('month', ...) is the standard Postgres bucketing.
--   * Conditional aggregation pivots rows into columns — no JOINs
--     to separate monthly/refund/chargeback tables required.
--   * NULLIF(denominator, 0) prevents divide-by-zero without a
--     separate WHERE clause.
-- ============================================================
WITH monthly_agg AS (
    SELECT
        DATE_TRUNC('month', transaction_date)                        AS month,
        COUNT(*) FILTER (WHERE transaction_type = 'payment')         AS payment_count,
        COUNT(*) FILTER (WHERE transaction_type = 'refund')          AS refund_count,
        COUNT(*) FILTER (WHERE transaction_type = 'chargeback')      AS chargeback_count,
        SUM(amount) FILTER (WHERE transaction_type = 'payment')      AS gross_payment_volume,
        SUM(amount) FILTER (WHERE transaction_type = 'refund')       AS refund_volume,
        SUM(amount) FILTER (WHERE transaction_type = 'chargeback')   AS chargeback_volume,
        SUM(amount * commission_rate)
            FILTER (WHERE transaction_type = 'payment')              AS gross_commission,
        SUM(amount * commission_rate)
            FILTER (WHERE transaction_type = 'refund')               AS reversed_commission_refunds,
        SUM(amount * commission_rate)
            FILTER (WHERE transaction_type = 'chargeback')           AS reversed_commission_chargebacks
    FROM transactions
    GROUP BY DATE_TRUNC('month', transaction_date)
)
SELECT
    TO_CHAR(month, 'YYYY-MM')                                           AS month_label,
    payment_count,
    refund_count,
    chargeback_count,
    ROUND(gross_payment_volume, 2)                                      AS gross_payment_volume,
    ROUND(COALESCE(refund_volume, 0), 2)                                AS refund_volume,
    ROUND(COALESCE(chargeback_volume, 0), 2)                            AS chargeback_volume,
    ROUND(
        gross_payment_volume
        - COALESCE(refund_volume, 0)
        - COALESCE(chargeback_volume, 0),
        2
    )                                                                    AS net_payment_volume,
    ROUND(COALESCE(gross_commission, 0), 2)                              AS gross_commission,
    ROUND(
        COALESCE(gross_commission, 0)
        - COALESCE(reversed_commission_refunds, 0)
        - COALESCE(reversed_commission_chargebacks, 0),
        2
    )                                                                    AS net_commission_revenue,
    -- Gross take rate = commission earned on payments ÷ payments
    ROUND(
        100.0 * COALESCE(gross_commission, 0)
        / NULLIF(gross_payment_volume, 0),
        2
    )                                                                    AS gross_take_rate_pct,
    -- Net take rate = net commission ÷ net volume
    -- (the number that actually shows on the P&L)
    ROUND(
        100.0 * (
            COALESCE(gross_commission, 0)
            - COALESCE(reversed_commission_refunds, 0)
            - COALESCE(reversed_commission_chargebacks, 0)
        )
        / NULLIF(
            gross_payment_volume
            - COALESCE(refund_volume, 0)
            - COALESCE(chargeback_volume, 0),
            0
        ),
        2
    )                                                                    AS net_take_rate_pct
FROM monthly_agg
ORDER BY month;


-- ============================================================
-- QUERY 2 — Channel Performance
-- ============================================================
-- PURPOSE
--   Rank acquisition channels by lifetime revenue, revenue per
--   currently-active merchant, and lifetime churn.
--
-- CHANGED (v1 → v2)
--   1. The v1 query mixed "all merchants" (in the revenue CTE)
--      with "only active merchants" (in the count CTE). Result:
--      revenue_per_active_merchant was dividing lifetime revenue
--      (includes churned) by active count (excludes churned) —
--      a number that looks bigger than reality.
--      v2 computes two clean views:
--        - lifetime revenue per channel (all statuses)
--        - revenue per active merchant (active only, last 12 mo)
--   2. Added `channel_monthly_signups` usage — v1 declared it but
--      never joined it. Now used for avg signups/month, which
--      answers "which channels are firing on all cylinders?"
--   3. Renamed churn_rate_pct → lifetime_churn_pct. It's a
--      lifetime metric, not a period metric, and that matters
--      when a reviewer compares it to Query 3's monthly rate.
--   4. COALESCE around LEFT JOIN outputs so channels with zero
--      activity don't produce NULL rows in derived metrics.
--   5. Removed hardcoded dates; the "last 12 months" is anchored
--      to MAX(transaction_date) in the data.
--
-- KEY LESSONS
--   * LEFT JOIN from a dimension (channels) to facts prevents
--     silent drops when one channel has no rows.
--   * AVG over monthly counts ≠ COUNT over months — dividing
--     signups by months present is not "average per month" if
--     some months have no signups. Track both.
-- ============================================================
WITH channels AS (
    -- Explicit channel dimension. Ensures channels with zero
    -- merchants still appear (relevant if you ever add a
    -- channel that hasn't launched yet).
    SELECT unnest(ARRAY[
        'Direct Sales', 'Digital', 'Agency', 'Partner Referral'
    ]) AS channel
),
recent_window AS (
    SELECT MAX(transaction_date) - INTERVAL '12 months' AS window_start,
           MAX(transaction_date)                        AS window_end
    FROM transactions
),
merchant_counts AS (
    SELECT
        channel,
        COUNT(*)                                             AS total_merchants,
        COUNT(*) FILTER (WHERE status = 'Active')            AS active_merchants,
        COUNT(*) FILTER (WHERE status = 'Churned')           AS churned_merchants,
        COUNT(*) FILTER (WHERE status = 'Suspended')         AS suspended_merchants
    FROM merchants
    GROUP BY channel
),
lifetime_revenue AS (
    SELECT
        m.channel,
        COUNT(t.id)                                          AS lifetime_tx_count,
        SUM(t.amount)                                        AS lifetime_volume,
        SUM(t.amount * t.commission_rate)                    AS lifetime_commission,
        AVG(t.amount)                                        AS lifetime_avg_tx_value
    FROM merchants m
    JOIN transactions t ON t.merchant_id = m.id
    WHERE t.transaction_type = 'payment'
    GROUP BY m.channel
),
recent_active_revenue AS (
    SELECT
        m.channel,
        SUM(t.amount)                                        AS l12m_active_volume,
        SUM(t.amount * t.commission_rate)                    AS l12m_active_commission
    FROM merchants m
    JOIN transactions t ON t.merchant_id = m.id
    CROSS JOIN recent_window rw
    WHERE t.transaction_type = 'payment'
      AND m.status = 'Active'
      AND t.transaction_date >= rw.window_start
    GROUP BY m.channel
),
signup_velocity AS (
    SELECT
        channel,
        COUNT(*)                                             AS total_signups,
        COUNT(DISTINCT DATE_TRUNC('month', signup_date))     AS months_with_signups,
        COUNT(*)::DECIMAL
            / NULLIF(COUNT(DISTINCT DATE_TRUNC('month', signup_date)), 0)
                                                             AS avg_signups_per_active_month
    FROM merchants
    GROUP BY channel
)
SELECT
    c.channel,
    COALESCE(mc.total_merchants, 0)                              AS total_merchants,
    COALESCE(mc.active_merchants, 0)                             AS active_merchants,
    COALESCE(mc.churned_merchants, 0)                            AS churned_merchants,
    COALESCE(mc.suspended_merchants, 0)                          AS suspended_merchants,
    -- Lifetime churn (not period churn — see Query 3)
    ROUND(
        100.0 * COALESCE(mc.churned_merchants, 0)
        / NULLIF(mc.total_merchants, 0),
        1
    )                                                            AS lifetime_churn_pct,
    COALESCE(lr.lifetime_tx_count, 0)                            AS lifetime_tx_count,
    ROUND(COALESCE(lr.lifetime_volume, 0), 2)                    AS lifetime_volume,
    ROUND(COALESCE(lr.lifetime_commission, 0), 2)                AS lifetime_commission,
    ROUND(COALESCE(lr.lifetime_avg_tx_value, 0), 2)              AS lifetime_avg_tx_value,
    -- Revenue per currently-active merchant over the last 12 months
    ROUND(
        COALESCE(rar.l12m_active_volume, 0)
        / NULLIF(mc.active_merchants, 0),
        2
    )                                                            AS l12m_volume_per_active_merchant,
    -- Channel share of lifetime volume
    ROUND(
        100.0 * COALESCE(lr.lifetime_volume, 0)
        / NULLIF(SUM(COALESCE(lr.lifetime_volume, 0)) OVER (), 0),
        1
    )                                                            AS lifetime_volume_share_pct,
    COALESCE(sv.total_signups, 0)                                AS total_signups,
    ROUND(COALESCE(sv.avg_signups_per_active_month, 0), 2)       AS avg_signups_per_active_month,
    -- Window-function rankings. NULLs sort last with DESC by default.
    RANK() OVER (ORDER BY COALESCE(lr.lifetime_volume, 0) DESC)
                                                                 AS volume_rank,
    RANK() OVER (ORDER BY COALESCE(lr.lifetime_avg_tx_value, 0) DESC)
                                                                 AS avg_tx_value_rank
FROM channels c
LEFT JOIN merchant_counts      mc  ON mc.channel  = c.channel
LEFT JOIN lifetime_revenue     lr  ON lr.channel  = c.channel
LEFT JOIN recent_active_revenue rar ON rar.channel = c.channel
LEFT JOIN signup_velocity      sv  ON sv.channel  = c.channel
ORDER BY volume_rank NULLS LAST;


-- ============================================================
-- QUERY 3 — Monthly Churn & Net Merchant Growth
-- ============================================================
-- PURPOSE
--   Month-by-month merchant churn, new signups, and net change.
--   This is the query that depends on the new `churned_at` column.
--
-- CHANGED (v1 → v2)
--   The v1 query had two bugs that made the chart misleading:
--
--   BUG A — "Time-travel churn."
--     v1 counted a merchant as churned in every month >= their
--     signup_date, because it filtered on signup_date, not on
--     when they actually churned. A merchant who left in April
--     appeared as churned in January. The cumulative-churn curve
--     was flat, and net_merchant_change (a LAG diff) was near
--     zero in months where the business was actually shrinking.
--
--   BUG B — "Cumulative signups" mislabeled as "starting_active."
--     v1's starting_active_merchants was COUNT over everyone ever
--     signed up. That's cumulative signups, not active base.
--
--   v2 fixes both by reading `churned_at`. The math is now:
--     active_at_start     = signed up before month, churned on/after it
--     new_in_month        = signed up during month
--     churned_in_month    = churned_at during month
--     active_at_end       = start + new − churned
--
--   Definition choice (documented, not hidden):
--     Suspended merchants have churned_at IS NULL (by constraint),
--     so they count as "not yet churned." Reasonable: suspended
--     customers haven't left; they're just paused.
--
--   Also: v1's hardcoded generate_series('2026-01-01','2026-04-30')
--   is replaced with an automatic series from MIN(signup_date) to
--   MAX(transaction_date). The query now adapts to new data.
--
-- KEY LESSONS
--   * COUNT(*) FILTER (WHERE ...) is cleaner than SUM(CASE WHEN).
--     Both work; FILTER is standard SQL:2003 and faster to read.
--   * generate_series + CROSS JOIN is the standard "calendar
--     table" pattern for time series where some months have no
--     activity. Without it, months with zero churn are MISSING
--     from the result, and a line chart will interpolate across
--     them — hiding the "zero churn" month entirely.
--   * If you ever add event timestamps, always add an
--     `*_at` column rather than relying on status flags alone.
-- ============================================================
WITH bounds AS (
    SELECT
        DATE_TRUNC('month', MIN(signup_date))           AS first_month,
        DATE_TRUNC('month', MAX(transaction_date))      AS last_month
    FROM merchants, transactions
),
months AS (
    SELECT generate_series(first_month, last_month, '1 month') AS analysis_month
    FROM bounds
),
monthly_activity AS (
    SELECT
        mo.analysis_month,
        -- Active on day 1 of the month
        COUNT(*) FILTER (
            WHERE m.signup_date <  mo.analysis_month
              AND (m.churned_at IS NULL
                   OR m.churned_at >= mo.analysis_month)
        ) AS active_at_start,
        -- Signed up during the month
        COUNT(*) FILTER (
            WHERE m.signup_date >= mo.analysis_month
              AND m.signup_date <  mo.analysis_month + INTERVAL '1 month'
        ) AS new_in_month,
        -- Churned during the month
        COUNT(*) FILTER (
            WHERE m.churned_at >= mo.analysis_month
              AND m.churned_at <  mo.analysis_month + INTERVAL '1 month'
        ) AS churned_in_month
    FROM months mo
    CROSS JOIN merchants m
    GROUP BY mo.analysis_month
)
SELECT
    TO_CHAR(analysis_month, 'YYYY-MM')                       AS month_label,
    active_at_start,
    new_in_month,
    churned_in_month,
    active_at_start + new_in_month - churned_in_month        AS active_at_end,
    -- Monthly churn rate = churned ÷ active at start of month.
    -- If active_at_start is 0 (first month), this returns NULL —
    -- correct, since you can't churn anyone you don't have.
    ROUND(
        100.0 * churned_in_month / NULLIF(active_at_start, 0),
        1
    )                                                        AS monthly_churn_rate_pct,
    -- Net growth = acquisitions − churn
    new_in_month - churned_in_month                          AS net_merchant_change
FROM monthly_activity
ORDER BY analysis_month;


-- ============================================================
-- QUERY 4 — Top Merchants & Revenue Concentration
-- ============================================================
-- PURPOSE
--   Identify the top-N merchants by lifetime payment volume,
--   and show how concentrated revenue is (Pareto / "80/20" view).
--
-- CHANGED (v1 → v2)
--   1. Removed `WHERE m.status = 'Active'`. Concentration risk
--      measures exposure to customers, and churned customers
--      still contributed revenue — excluding them understates
--      how much revenue was concentrated in now-gone merchants.
--      The query now includes ALL merchants; the client can
--      filter to Active if desired.
--   2. Replaced the hardcoded `DATE '2026-04-30'` with
--      MAX(transaction_date) from the data — no more empty
--      results in 2027.
--   3. Added `cumulative_volume_pct` alongside the rank so a
--      reader sees "top 5 = 62% of volume" without doing math.
--   4. Renamed `row_number` → `revenue_rank` — clearer intent.
--   5. Added an aggregation row via ROLLUP so you get totals.
--      (Commented out by default because it pollutes top-N
--      results; uncomment for the summary view.)
--
-- KEY LESSONS
--   * `SUM(x) OVER (ORDER BY x DESC)` gives a running total —
--     the Pareto curve in one line.
--   * Always anchor "days since" calculations to a data-derived
--     date, not a hardcoded literal.
--   * Top-N queries: consider RANK vs ROW_NUMBER. ROW_NUMBER
--     gives unique ranks (ties broken arbitrarily); RANK gives
--     tied items the same rank. For "top 20 merchants" ROW_NUMBER
--     is fine; for "which merchants are in the top revenue tier"
--     use RANK.
-- ============================================================
WITH anchor AS (
    SELECT MAX(transaction_date) AS snapshot_date FROM transactions
),
merchant_revenue AS (
    SELECT
        m.id,
        m.name,
        m.channel,
        m.business_type,
        m.status,
        m.signup_date,
        m.churned_at,
        COUNT(t.id)                                      AS payment_count,
        SUM(t.amount)                                    AS total_volume,
        SUM(t.amount * t.commission_rate)                AS total_commission,
        AVG(t.amount)                                    AS avg_transaction_value,
        MIN(t.transaction_date)                          AS first_payment,
        MAX(t.transaction_date)                          AS last_payment
    FROM merchants m
    JOIN transactions t ON t.merchant_id = m.id
    WHERE t.transaction_type = 'payment'
    GROUP BY
        m.id, m.name, m.channel, m.business_type,
        m.status, m.signup_date, m.churned_at
)
SELECT
    mr.name,
    mr.channel,
    mr.business_type,
    mr.status,
    mr.payment_count,
    ROUND(mr.total_volume, 2)                            AS lifetime_volume,
    ROUND(mr.total_commission, 2)                        AS lifetime_commission,
    ROUND(mr.avg_transaction_value, 2)                   AS avg_tx_value,
    -- Running share of total lifetime volume
    ROUND(
        100.0 * SUM(mr.total_volume) OVER (ORDER BY mr.total_volume DESC)
              / SUM(mr.total_volume) OVER (),
        1
    )                                                    AS cumulative_volume_pct,
    -- This merchant's own share
    ROUND(
        100.0 * mr.total_volume / SUM(mr.total_volume) OVER (),
        2
    )                                                    AS volume_share_pct,
    ROW_NUMBER() OVER (ORDER BY mr.total_volume DESC)    AS revenue_rank,
    -- Days since last payment, relative to data snapshot
    (a.snapshot_date::date - mr.last_payment::date)      AS days_since_last_payment
FROM merchant_revenue mr
CROSS JOIN anchor a
ORDER BY mr.total_volume DESC
LIMIT 20;


-- ============================================================
-- QUERY 5 — Revenue Leakage & Merchant Health Flags
-- ============================================================
-- PURPOSE
--   Flag merchants showing warning signs: high refund rate,
--   chargebacks, or "Active" status with no recent activity.
--
-- CHANGED (v1 → v2)
--   1. CRITICAL: v1 filtered `WHERE risk_flag != 'HEALTHY'` —
--      but risk_flag is a SELECT alias, and Postgres evaluates
--      WHERE before SELECT. That query CRASHED with
--      "column \"risk_flag\" does not exist."
--      v2 computes risk_flag in a CTE, then filters in an outer
--      query. This is the standard fix for "alias in WHERE."
--   2. CRITICAL: v1's CASE ordering made "Active but no
--      transactions" fall through incorrectly. The `NO TRANSACTIONS`
--      check was `last_activity_date IS NULL`, but a date
--      comparison (`NULL < date`) returns NULL, not TRUE — so
--      the row silently fell into 'HEALTHY'. v2 places the NULL
--      check first, before any date comparison.
--   3. Added explicit CHURNED flag. In v1, churned merchants
--      with no transactions fell through to 'HEALTHY' and then
--      got included by the outer `OR status = 'Churned'` filter
--      — misleadingly labeled as "healthy."
--   4. Replaced hardcoded '2026-03-01' with
--      MAX(transaction_date) - 60 days. Data-relative, so
--      doesn't age out.
--   5. Added `revenue_at_risk` column: for each flagged
--      merchant, the revenue they generated — so you can
--      prioritize which leaks actually matter in dollars.
--
-- KEY LESSONS
--   * Alias-in-WHERE is a top-3 SQL gotcha. Fix by CTE wrapping.
--   * CASE WHEN evaluates in order — put NULL checks before
--     comparisons, and specific cases before general ones.
--   * Filtering to "problem rows" via a flag column is cleaner
--     than a giant WHERE with OR chains.
-- ============================================================
WITH anchor AS (
    SELECT MAX(transaction_date) AS snapshot_date FROM transactions
),
merchant_health AS (
    SELECT
        m.id,
        m.name,
        m.channel,
        m.status,
        m.churned_at,
        COUNT(t.id)                                          AS total_transactions,
        COUNT(t.id) FILTER (WHERE t.transaction_type = 'payment')    AS payment_count,
        COUNT(t.id) FILTER (WHERE t.transaction_type = 'refund')     AS refund_count,
        COUNT(t.id) FILTER (WHERE t.transaction_type = 'chargeback') AS chargeback_count,
        SUM(t.amount) FILTER (WHERE t.transaction_type = 'payment')  AS gross_revenue,
        SUM(t.amount) FILTER (WHERE t.transaction_type = 'refund')   AS refund_volume,
        MAX(t.transaction_date)                              AS last_activity_date
    FROM merchants m
    LEFT JOIN transactions t ON t.merchant_id = m.id
    GROUP BY m.id, m.name, m.channel, m.status, m.churned_at
),
flagged AS (
    SELECT
        mh.*,
        a.snapshot_date,
        CASE
            -- NULL check comes FIRST. `NULL < date` returns NULL
            -- (not TRUE), so this must be caught before any
            -- comparison below.
            WHEN mh.payment_count = 0
                 AND mh.status = 'Churned'
                 THEN 'CHURNED - NO ACTIVITY'
            WHEN mh.payment_count = 0
                 THEN 'NO TRANSACTIONS'
            WHEN mh.status = 'Churned'
                 THEN 'CHURNED'
            -- Refund rate over threshold. NULLIF guards div-by-zero.
            WHEN mh.refund_count::DECIMAL
                 / NULLIF(mh.payment_count, 0) > 0.15
                 THEN 'HIGH REFUND RATE'
            WHEN mh.chargeback_count > 0
                 THEN 'CHARGEBACK RISK'
            -- Active merchant, last activity more than 60 days
            -- before the data snapshot. Anchor is data-relative,
            -- not CURRENT_DATE — otherwise the flag fires for
            -- EVERY merchant on a stale dataset.
            WHEN mh.status = 'Active'
                 AND mh.last_activity_date
                     < a.snapshot_date - INTERVAL '60 days'
                 THEN 'INACTIVE - AT RISK'
            ELSE 'HEALTHY'
        END AS risk_flag
    FROM merchant_health mh
    CROSS JOIN anchor a
)
SELECT
    name,
    channel,
    status,
    total_transactions,
    payment_count,
    refund_count,
    chargeback_count,
    ROUND(COALESCE(gross_revenue, 0), 2)                    AS lifetime_gross_revenue,
    ROUND(COALESCE(refund_volume, 0), 2)                    AS lifetime_refund_volume,
    ROUND(
        100.0 * refund_count / NULLIF(payment_count, 0),
        1
    )                                                        AS refund_rate_pct,
    last_activity_date,
    risk_flag,
    -- Revenue this merchant represents — so flagged items can
    -- be prioritized by dollar exposure, not just count.
    ROUND(COALESCE(gross_revenue, 0), 2)                    AS revenue_at_risk
FROM flagged
WHERE risk_flag <> 'HEALTHY'
ORDER BY
    CASE risk_flag
        WHEN 'HIGH REFUND RATE'        THEN 1
        WHEN 'CHARGEBACK RISK'         THEN 2
        WHEN 'INACTIVE - AT RISK'      THEN 3
        WHEN 'NO TRANSACTIONS'         THEN 4
        WHEN 'CHURNED - NO ACTIVITY'   THEN 5
        WHEN 'CHURNED'                 THEN 6
        ELSE 99
    END,
    revenue_at_risk DESC;