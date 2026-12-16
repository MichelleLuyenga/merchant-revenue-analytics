-- ============================================================
-- DATA QUALITY CHECKS
-- ============================================================
-- Each query returns a count of violations that should be 0.
-- Run this BEFORE any analysis; if a check fails, the
-- analytical results are not trustworthy.
-- Pattern: "assertion as query" — standard in dbt tests and
-- data engineering, but valuable for any analyst to show.
-- ============================================================

-- 1. Duplicate transaction IDs
SELECT 'duplicate_transaction_ids' AS check_name, COUNT(*) AS violations
FROM (SELECT id FROM transactions GROUP BY id HAVING COUNT(*) > 1) d;

-- 2. Orphan transactions (merchant_id not in merchants)
SELECT 'orphan_transactions' AS check_name, COUNT(*) AS violations
FROM transactions t
LEFT JOIN merchants m ON t.merchant_id = m.id
WHERE m.id IS NULL;

-- 3. Non-positive amounts (schema CHECK should prevent, but verify)
SELECT 'non_positive_amounts' AS check_name, COUNT(*) AS violations
FROM transactions WHERE amount <= 0;

-- 4. Transactions before merchant signup
SELECT 'transactions_before_signup' AS check_name, COUNT(*) AS violations
FROM transactions t
JOIN merchants m ON t.merchant_id = m.id
WHERE t.transaction_date < m.signup_date::timestamptz;

-- 5. Transactions after merchant churn
SELECT 'transactions_after_churn' AS check_name, COUNT(*) AS violations
FROM transactions t
JOIN merchants m ON t.merchant_id = m.id
WHERE m.churned_at IS NOT NULL
  AND t.transaction_date > m.churned_at;

-- 6. Churned status without churned_at
SELECT 'churned_without_date' AS check_name, COUNT(*) AS violations
FROM merchants WHERE status = 'Churned' AND churned_at IS NULL;

-- 7. Non-churned status with churned_at
SELECT 'active_with_churn_date' AS check_name, COUNT(*) AS violations
FROM merchants WHERE status <> 'Churned' AND churned_at IS NOT NULL;

-- 8. Churned before signup
SELECT 'churned_before_signup' AS check_name, COUNT(*) AS violations
FROM merchants
WHERE churned_at IS NOT NULL AND churned_at < signup_date::timestamptz;

-- 9. Commission rate out of expected range (0–10%)
SELECT 'commission_rate_out_of_range' AS check_name, COUNT(*) AS violations
FROM transactions WHERE commission_rate < 0 OR commission_rate > 0.10;

-- 10. Null required fields
SELECT 'null_required_fields' AS check_name, COUNT(*) AS violations
FROM merchants
WHERE name IS NULL OR signup_date IS NULL
   OR channel IS NULL OR status IS NULL;

-- 11. Transaction type distribution (sanity, not a pass/fail)
SELECT
    transaction_type,
    COUNT(*) AS tx_count,
    ROUND(100.0 * COUNT(*) / SUM(COUNT(*)) OVER (), 2) AS pct
FROM transactions
GROUP BY transaction_type
ORDER BY tx_count DESC;

-- 12. Date range sanity
SELECT
    MIN(transaction_date) AS min_tx_date,
    MAX(transaction_date) AS max_tx_date,
    MIN(signup_date)      AS min_signup_date,
    MAX(churned_at)       AS max_churn_date
FROM transactions, merchants;