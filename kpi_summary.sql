-- ============================================================
-- KPI SUMMARY — Top-line metrics in one row
-- ============================================================
-- PURPOSE
--   Single-row dashboard snapshot: merchant counts, churn,
--   payment volume, commission revenue, take rate, refund
--   and chargeback rates.
--
-- KEY LESSONS
--   * Separate CTEs for "merchant-side" and "transaction-side"
--     KPIs keep the logic readable; CROSS JOIN combines them.
--   * Every ratio uses NULLIF(denominator, 0) — never assume
--     the denominator is non-zero in a production query.
-- ============================================================
WITH anchor AS (
    SELECT MAX(transaction_date) AS snapshot_date FROM transactions
),
merchant_kpis AS (
    SELECT
        COUNT(*)                                          AS total_merchants,
        COUNT(*) FILTER (WHERE status = 'Active')         AS active_merchants,
        COUNT(*) FILTER (WHERE status = 'Churned')        AS churned_merchants,
        COUNT(*) FILTER (WHERE status = 'Suspended')      AS suspended_merchants
    FROM merchants
),
tx_kpis AS (
    SELECT
        COUNT(*) FILTER (WHERE transaction_type = 'payment')    AS payment_count,
        COUNT(*) FILTER (WHERE transaction_type = 'refund')     AS refund_count,
        COUNT(*) FILTER (WHERE transaction_type = 'chargeback') AS chargeback_count,
        SUM(amount) FILTER (WHERE transaction_type = 'payment')    AS gross_payment_volume,
        SUM(amount) FILTER (WHERE transaction_type = 'refund')     AS refund_volume,
        SUM(amount) FILTER (WHERE transaction_type = 'chargeback') AS chargeback_volume,
        SUM(amount * commission_rate) FILTER (WHERE transaction_type = 'payment')    AS gross_commission,
        SUM(amount * commission_rate) FILTER (WHERE transaction_type IN ('refund','chargeback')) AS reversed_commission
    FROM transactions
)
SELECT
    mk.total_merchants,
    mk.active_merchants,
    mk.churned_merchants,
    mk.suspended_merchants,
    ROUND(100.0 * mk.churned_merchants / NULLIF(mk.total_merchants, 0), 1) AS lifetime_churn_pct,
    tk.payment_count,
    tk.refund_count,
    tk.chargeback_count,
    ROUND(tk.gross_payment_volume, 2)                                     AS gross_payment_volume,
    ROUND(tk.gross_payment_volume
          - COALESCE(tk.refund_volume, 0)
          - COALESCE(tk.chargeback_volume, 0), 2)                         AS net_payment_volume,
    ROUND(tk.gross_commission, 2)                                         AS gross_commission,
    ROUND(tk.gross_commission - COALESCE(tk.reversed_commission, 0), 2)   AS net_commission_revenue,
    ROUND(
        100.0 * (tk.gross_commission - COALESCE(tk.reversed_commission, 0))
        / NULLIF(
            tk.gross_payment_volume
            - COALESCE(tk.refund_volume, 0)
            - COALESCE(tk.chargeback_volume, 0),
            0
        ), 2
    )                                                                      AS net_take_rate_pct,
    ROUND(100.0 * tk.refund_count     / NULLIF(tk.payment_count, 0), 2)   AS refund_rate_pct,
    ROUND(100.0 * tk.chargeback_count / NULLIF(tk.payment_count, 0), 2)   AS chargeback_rate_pct,
    a.snapshot_date
FROM merchant_kpis mk
CROSS JOIN tx_kpis tk
CROSS JOIN anchor a;