# Interview notes (do not upload)

1. **How do you stop two payments spending the same money?** The trigger takes a row lock with FOR UPDATE, so the second payment waits for the first to commit and then sees the new balance. The CHECK constraint is a second safety net: the concurrency test would still pass with only that.
2. **Why NUMERIC and not FLOAT?** Floats cannot store 0.1 exactly, so sums drift.
3. **Why triggers?** Balance, payment and audit row change in one transaction. Downside: hidden logic that is harder to debug.
4. **Isolation level?** Default READ COMMITTED. Row locks are enough because each check touches one account row.
5. **Gaps and islands?** date minus ROW_NUMBER is constant across consecutive days.
6. **Sessions?** LAG finds the previous event, a gap over 30 minutes flags a new one, a running SUM numbers them.
7. **ROWS vs RANGE?** ROWS counts rows. RANGE uses values, so the last 10 minutes of timestamps.
8. **Composite index order (user_id, created_at)?** Equality column first, range column second.
9. **Why create triggers after loading?** Otherwise history would be debited again.
10. **Limits?** Synthetic data, one currency, no partitioning. Partition transactions by month at large scale.
