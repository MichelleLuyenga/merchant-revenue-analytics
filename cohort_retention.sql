-- ============================================================
-- COHORT RETENTION — Signup month → transaction activity
-- ============================================================
-- PURPOSE
--   For each signup cohort (merchants who signed up in the
--   same month), show what % made at least one payment in
--   month 0, 1, 2, ... after signup. This reveals whether
--   newer cohorts retain better or worse than older ones.
--
-- KEY LESSONS
--   * Cohort analysis = group by "when they started", then
--     measure behavior over "months since start". The join
--     key is the offset, not the calendar month.
--   * COUNT(DISTINCT merchant_id) is essential — a merchant
--     with 5 payments in month 3 still counts as 1 retained
--     merchant, not 5.
--   * Month offset = (year_diff * 12) + month_diff.
--   * With only ~50 merchants, cohort sizes are small (2–10).
--     That's fine for demonstrating the technique; note it
--     as a limitation in the README.
-- ============================================================
WITH merchant_cohorts AS (
    SELECT
        id                                         AS merchant_id,
        DATE_TRUNC('month', signup_date)           AS cohort_month
    FROM merchants
),
monthly_active AS (
    -- Distinct merchant × activity month pairs (payments only)
    SELECT DISTINCT
        t.merchant_id,
        DATE_TRUNC('month', t.transaction_date)    AS activity_month
    FROM transactions t
    WHERE t.transaction_type = 'payment'
),
cohort_activity AS (
    SELECT
        c.cohort_month,
        (
            (EXTRACT(YEAR  FROM ma.activity_month) - EXTRACT(YEAR  FROM c.cohort_month)) * 12
          + (EXTRACT(MONTH FROM ma.activity_month) - EXTRACT(MONTH FROM c.cohort_month))
        )::INT                                     AS month_offset,
        COUNT(DISTINCT c.merchant_id)              AS active_merchants
    FROM merchant_cohorts c
    JOIN monthly_active ma ON ma.merchant_id = c.merchant_id
    GROUP BY c.cohort_month, month_offset
),
cohort_sizes AS (
    SELECT cohort_month, COUNT(*) AS cohort_size
    FROM merchant_cohorts
    GROUP BY cohort_month
)
SELECT
    TO_CHAR(ca.cohort_month, 'YYYY-MM')            AS cohort,
    cs.cohort_size,
    ca.month_offset,
    ca.active_merchants,
    ROUND(
        100.0 * ca.active_merchants / NULLIF(cs.cohort_size, 0),
        1
    )                                              AS retention_pct
FROM cohort_activity ca
JOIN cohort_sizes cs ON cs.cohort_month = ca.cohort_month
WHERE ca.month_offset BETWEEN 0 AND 12
ORDER BY ca.cohort_month, ca.month_offset;