-- ============================================================
-- MERCHANT SEGMENTATION — RFM (Recency, Frequency, Monetary)
-- ============================================================
-- PURPOSE
--   Score each merchant 1–5 on Recency, Frequency, and
--   Monetary value, then bucket them into named segments
--   (Champions, Loyal, At Risk, Lost, etc.) so the business
--   can target retention and upsell campaigns.
--
-- KEY LESSONS
--   * NTILE(5) partitions rows into 5 roughly equal buckets —
--     the standard RFM scoring trick.
--   * Recency is scored INVERTED: smaller days_since = better
--     = score 5. So ORDER BY recency_days ASC gives the
--     most-recent merchants the highest NTILE bucket.
--   * Merchants with zero payments are excluded — they can't
--     be scored on Recency/Frequency/Monetary.
--   * Segment rules are a business choice; document them.
-- ============================================================
WITH anchor AS (
    SELECT MAX(transaction_date) AS snapshot_date FROM transactions
),
rfm_base AS (
    SELECT
        m.id                                                    AS merchant_id,
        m.name,
        m.channel,
        m.status,
        MAX(t.transaction_date)                                 AS last_payment,
        COUNT(*) FILTER (WHERE t.transaction_type = 'payment')  AS payment_count,
        SUM(t.amount) FILTER (WHERE t.transaction_type = 'payment') AS total_volume
    FROM merchants m
    LEFT JOIN transactions t ON t.merchant_id = m.id
    GROUP BY m.id, m.name, m.channel, m.status
),
rfm_metrics AS (
    SELECT
        r.*,
        (a.snapshot_date::date - r.last_payment::date) AS recency_days
    FROM rfm_base r
    CROSS JOIN anchor a
    WHERE r.last_payment IS NOT NULL       -- exclude zero-payment merchants
),
rfm_scores AS (
    SELECT
        *,
        NTILE(5) OVER (ORDER BY recency_days ASC)  AS r_score,
        NTILE(5) OVER (ORDER BY payment_count ASC) AS f_score,
        NTILE(5) OVER (ORDER BY total_volume ASC)  AS m_score
    FROM rfm_metrics
),
rfm_segmented AS (
    SELECT
        *,
        CASE
            WHEN r_score >= 4 AND f_score >= 4 AND m_score >= 4 THEN 'Champions'
            WHEN r_score >= 3 AND f_score >= 3                  THEN 'Loyal'
            WHEN r_score >= 4 AND f_score <= 2                  THEN 'New / Promising'
            WHEN r_score <= 2 AND f_score >= 3                  THEN 'At Risk'
            WHEN r_score <= 2 AND f_score <= 2                  THEN 'Lost'
            ELSE 'Regular'
        END AS segment
    FROM rfm_scores
)
SELECT
    segment,
    COUNT(*)                                AS merchant_count,
    ROUND(AVG(recency_days), 1)             AS avg_recency_days,
    ROUND(AVG(payment_count), 1)            AS avg_frequency,
    ROUND(AVG(total_volume), 2)             AS avg_monetary,
    ROUND(SUM(total_volume), 2)             AS segment_volume,
    ROUND(
        100.0 * SUM(total_volume) / SUM(SUM(total_volume)) OVER (),
        1
    )                                       AS volume_share_pct
FROM rfm_segmented
GROUP BY segment
ORDER BY segment_volume DESC;

-- Optional: drill-down — list merchants in the "At Risk" segment
-- with their revenue so account managers can prioritize calls.
-- (Uncomment to run.)
/*
WITH anchor AS (
    SELECT MAX(transaction_date) AS snapshot_date FROM transactions
),
...  -- same CTEs as above, then:
SELECT name, channel, recency_days, payment_count, total_volume, segment
FROM rfm_segmented
WHERE segment = 'At Risk'
ORDER BY total_volume DESC;
*/