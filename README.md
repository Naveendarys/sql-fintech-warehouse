# SQL Fintech Warehouse (PostgreSQL)

A synthetic payments warehouse with a tamper resistant ledger and ten analytical queries.

## Highlights
- **No double spending:** a trigger locks the account row with `SELECT ... FOR UPDATE`, with a `CHECK (balance >= 0)` behind it. A test fires 20 concurrent payments at a balance that covers 5, and exactly 5 succeed.
- **Immutable history:** payments cannot be edited or deleted. The only allowed change is SUCCESS to REFUNDED.
- **Exact money:** `NUMERIC`, never floating point.
- **Measured indexing:** `EXPLAIN ANALYZE` before and after a composite index.
- **Analytics:** cohort retention, funnel, sessionization, streaks (gaps and islands), recursive referral tree, velocity fraud rule, outliers, revenue deciles, top N per category.
- Deterministic data generator, 15 tests, GitHub Actions workflow.

## Run
```
# needs a running PostgreSQL 14 or newer
pip install -r requirements.txt
python3 run_queries.py
python3 -m unittest
```
Set `DATABASE_URL` to use another server (default `postgresql://postgres:postgres@localhost:5432/postgres`).

**Warning:** building drops and recreates the `fintech` schema. Use a throwaway database.

## Sample funnel
```
stage      users  pct_of_previous  pct_of_top
page_view  3000                    100.0
signup     1873   62.4             62.4
kyc        1321   70.5             44.0
add_money  1006   76.2             33.5
first_txn  811    80.6             27.0
```

## Index effect on one user lookup (about 5,900 rows, local machine)
Sequential scan 0.31 ms, index only scan 0.05 ms. The table is small, so treat this as a demonstration of the plan change, not a benchmark.
