-- Q1. Monthly signup cohort retention, share of cohort with a successful payment in each month since signup
WITH cohort AS (
    SELECT user_id, to_char(signup_date, 'YYYY-MM') AS cohort_month,
           EXTRACT(YEAR FROM signup_date) * 12 + EXTRACT(MONTH FROM signup_date) AS cohort_idx
    FROM users
),
activity AS (
    SELECT DISTINCT user_id,
           EXTRACT(YEAR FROM created_at) * 12 + EXTRACT(MONTH FROM created_at) AS act_idx
    FROM transactions
    WHERE status = 'SUCCESS'
),
sizes AS (
    SELECT cohort_month, COUNT(*) AS cohort_size FROM cohort GROUP BY cohort_month
)
SELECT c.cohort_month, s.cohort_size,
       ROUND(100.0 * COUNT(DISTINCT CASE WHEN a.act_idx - c.cohort_idx = 0 THEN a.user_id END) / s.cohort_size, 1) AS m0,
       ROUND(100.0 * COUNT(DISTINCT CASE WHEN a.act_idx - c.cohort_idx = 1 THEN a.user_id END) / s.cohort_size, 1) AS m1,
       ROUND(100.0 * COUNT(DISTINCT CASE WHEN a.act_idx - c.cohort_idx = 2 THEN a.user_id END) / s.cohort_size, 1) AS m2,
       ROUND(100.0 * COUNT(DISTINCT CASE WHEN a.act_idx - c.cohort_idx = 3 THEN a.user_id END) / s.cohort_size, 1) AS m3
FROM cohort c
JOIN sizes s ON s.cohort_month = c.cohort_month
LEFT JOIN activity a ON a.user_id = c.user_id
GROUP BY c.cohort_month, s.cohort_size
ORDER BY c.cohort_month
LIMIT 6;

-- Q2. Conversion funnel with step conversion and overall conversion
WITH first_step AS (
    SELECT user_id,
           MIN(CASE WHEN event_type = 'page_view' THEN ts END) AS t_view,
           MIN(CASE WHEN event_type = 'signup'    THEN ts END) AS t_signup,
           MIN(CASE WHEN event_type = 'kyc'       THEN ts END) AS t_kyc,
           MIN(CASE WHEN event_type = 'add_money' THEN ts END) AS t_money,
           MIN(CASE WHEN event_type = 'first_txn' THEN ts END) AS t_txn
    FROM events
    GROUP BY user_id
),
counts AS (
    SELECT 1 AS step, 'page_view' AS stage, COUNT(t_view) AS users FROM first_step
    UNION ALL SELECT 2, 'signup',    COUNT(CASE WHEN t_signup > t_view THEN 1 END) FROM first_step
    UNION ALL SELECT 3, 'kyc',       COUNT(CASE WHEN t_kyc > t_signup AND t_signup > t_view THEN 1 END) FROM first_step
    UNION ALL SELECT 4, 'add_money', COUNT(CASE WHEN t_money > t_kyc AND t_kyc > t_signup AND t_signup > t_view THEN 1 END) FROM first_step
    UNION ALL SELECT 5, 'first_txn', COUNT(CASE WHEN t_txn > t_money AND t_money > t_kyc AND t_kyc > t_signup AND t_signup > t_view THEN 1 END) FROM first_step
)
SELECT stage, users,
       ROUND(100.0 * users / LAG(users) OVER (ORDER BY step), 1) AS pct_of_previous,
       ROUND(100.0 * users / FIRST_VALUE(users) OVER (ORDER BY step), 1) AS pct_of_top
FROM counts
ORDER BY step;

-- Q3. Sessionization, a new session starts after 30 minutes of inactivity
WITH views AS (
    SELECT user_id, ts, EXTRACT(EPOCH FROM ts)::bigint AS epoch
    FROM events WHERE event_type = 'page_view'
),
flagged AS (
    SELECT user_id, ts, epoch,
           CASE WHEN epoch - LAG(epoch) OVER (PARTITION BY user_id ORDER BY epoch) > 1800
                  OR LAG(epoch) OVER (PARTITION BY user_id ORDER BY epoch) IS NULL
                THEN 1 ELSE 0 END AS is_new_session
    FROM views
),
sessions AS (
    SELECT user_id, epoch,
           SUM(is_new_session) OVER (PARTITION BY user_id ORDER BY epoch) AS session_no
    FROM flagged
),
per_session AS (
    SELECT user_id, session_no, COUNT(*) AS page_views, MAX(epoch) - MIN(epoch) AS duration_sec
    FROM sessions GROUP BY user_id, session_no
)
SELECT COUNT(*) AS total_sessions,
       ROUND(AVG(page_views), 2) AS avg_pages_per_session,
       ROUND(AVG(duration_sec) / 60.0, 1) AS avg_minutes,
       SUM(CASE WHEN page_views = 1 THEN 1 ELSE 0 END) AS bounce_sessions
FROM per_session;

-- Q4. Longest consecutive day payment streak per user, gaps and islands
WITH days AS (
    SELECT DISTINCT user_id, created_at::date AS day
    FROM transactions WHERE status = 'SUCCESS'
),
numbered AS (
    SELECT user_id, day,
           day - (ROW_NUMBER() OVER (PARTITION BY user_id ORDER BY day))::int AS grp
    FROM days
),
streaks AS (
    SELECT user_id, MIN(day) AS streak_start, MAX(day) AS streak_end, COUNT(*) AS streak_days
    FROM numbered GROUP BY user_id, grp
)
SELECT user_id, streak_start, streak_end, streak_days
FROM (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY user_id ORDER BY streak_days DESC, streak_start) AS rn
    FROM streaks
) ranked
WHERE rn = 1
ORDER BY streak_days DESC, user_id
LIMIT 5;

-- Q5. Referral network, recursive CTE for descendants and depth per root user
WITH RECURSIVE tree(root_id, user_id, depth) AS (
    SELECT user_id, user_id, 0 FROM users WHERE referred_by IS NULL
    UNION ALL
    SELECT t.root_id, u.user_id, t.depth + 1
    FROM tree t
    JOIN users u ON u.referred_by = t.user_id
)
SELECT root_id, COUNT(*) - 1 AS descendants, MAX(depth) AS max_depth
FROM tree
GROUP BY root_id
ORDER BY descendants DESC, root_id
LIMIT 5;

-- Q6. Daily payment volume with 7 day rolling average and day over day change
WITH daily AS (
    SELECT created_at::date AS day, SUM(amount) AS volume
    FROM transactions WHERE status = 'SUCCESS'
    GROUP BY day
)
SELECT day, ROUND(volume, 2) AS volume,
       ROUND(AVG(volume) OVER (ORDER BY day ROWS BETWEEN 6 PRECEDING AND CURRENT ROW), 2) AS rolling_7d_avg,
       ROUND(100.0 * (volume - LAG(volume) OVER (ORDER BY day)) / LAG(volume) OVER (ORDER BY day), 1) AS dod_pct
FROM daily
ORDER BY day DESC
LIMIT 7;

-- Q7. Velocity fraud rule, users with 4 or more payments inside any 10 minute window
WITH windowed AS (
    SELECT user_id, txn_id, created_at,
           COUNT(*) OVER w AS txns_in_10m,
           SUM(amount) OVER w AS amount_in_10m
    FROM transactions
    WINDOW w AS (PARTITION BY user_id ORDER BY created_at
                 RANGE BETWEEN INTERVAL '10 minutes' PRECEDING AND CURRENT ROW)
)
SELECT user_id, MAX(txns_in_10m) AS max_burst, ROUND(MAX(amount_in_10m), 2) AS burst_amount, MIN(created_at) AS first_flag
FROM windowed
WHERE txns_in_10m >= 4
GROUP BY user_id
ORDER BY max_burst DESC, user_id
LIMIT 5;

-- Q8. Amount outliers per merchant, more than 3 standard deviations from the merchant mean
WITH stats AS (
    SELECT merchant_id,
           AVG(amount) AS mean,
           STDDEV_POP(amount) AS stddev
    FROM transactions WHERE status = 'SUCCESS'
    GROUP BY merchant_id
)
SELECT t.txn_id, t.user_id, t.merchant_id, t.amount, ROUND(s.mean, 2) AS merchant_mean
FROM transactions t
JOIN stats s ON s.merchant_id = t.merchant_id
WHERE t.status = 'SUCCESS'
  AND ABS(t.amount - s.mean) > 3 * s.stddev
ORDER BY t.amount DESC
LIMIT 5;

-- Q9. Customer value deciles using NTILE, with share of total revenue per decile
WITH spend AS (
    SELECT user_id, SUM(amount) AS total FROM transactions WHERE status = 'SUCCESS' GROUP BY user_id
),
bucketed AS (
    SELECT user_id, total, NTILE(10) OVER (ORDER BY total DESC) AS decile FROM spend
)
SELECT decile, COUNT(*) AS users, ROUND(SUM(total), 0) AS revenue,
       ROUND(100.0 * SUM(total) / SUM(SUM(total)) OVER (), 1) AS pct_of_revenue
FROM bucketed
GROUP BY decile
ORDER BY decile;

-- Q10. Top 3 merchants per category by revenue, with refund rate
WITH m AS (
    SELECT me.category, me.name,
           SUM(CASE WHEN t.status = 'SUCCESS' THEN t.amount ELSE 0 END) AS revenue,
           ROUND(100.0 * SUM(CASE WHEN t.status = 'REFUNDED' THEN 1 ELSE 0 END) / COUNT(*), 1) AS refund_pct
    FROM transactions t
    JOIN merchants me ON me.merchant_id = t.merchant_id
    GROUP BY me.merchant_id
)
SELECT category, name, ROUND(revenue, 0) AS revenue, refund_pct
FROM (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY category ORDER BY revenue DESC) AS rn FROM m
) ranked
WHERE rn <= 3
ORDER BY category, rn;
