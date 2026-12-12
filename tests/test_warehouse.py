import unittest
from concurrent.futures import ThreadPoolExecutor
from decimal import Decimal

import psycopg

from build_db import DSN, HERE, build
from run_queries import split_queries


class WarehouseTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.conn = build()
        cls.queries = dict(
            (title.split(".")[0], sql) for title, sql in split_queries((HERE / "queries.sql").read_text()))

    @classmethod
    def tearDownClass(cls):
        cls.conn.close()

    def run_q(self, name):
        return self.conn.execute(self.queries[name]).fetchall()

    def test_build_is_deterministic(self):
        a = self.conn.execute("SELECT SUM(amount) FROM transactions").fetchone()
        with build() as other:
            b = other.execute("SELECT SUM(amount) FROM transactions").fetchone()
        self.assertEqual(a, b)

    def test_every_query_returns_rows(self):
        for name in self.queries:
            self.assertTrue(self.run_q(name), f"{name} returned no rows")

    def test_funnel_never_increases(self):
        users = [r[1] for r in self.run_q("Q2")]
        self.assertEqual(users, sorted(users, reverse=True))

    def test_sessions_cover_all_page_views(self):
        views = self.conn.execute("SELECT COUNT(*) FROM events WHERE event_type='page_view'").fetchone()[0]
        sessions, avg_pages = self.run_q("Q3")[0][:2]
        self.assertAlmostEqual(sessions * float(avg_pages), views, delta=sessions * 0.01)

    def test_referral_descendants_match_referred_users(self):
        referred = self.conn.execute("SELECT COUNT(*) FROM users WHERE referred_by IS NOT NULL").fetchone()[0]
        total = self.conn.execute("""
            WITH RECURSIVE tree(root_id, user_id) AS (
                SELECT user_id, user_id FROM users WHERE referred_by IS NULL
                UNION ALL SELECT t.root_id, u.user_id FROM tree t JOIN users u ON u.referred_by = t.user_id)
            SELECT COUNT(*) - COUNT(DISTINCT root_id) FROM tree""").fetchone()[0]
        self.assertEqual(referred, total)

    def test_velocity_rule_flags_planted_bursts(self):
        for _, burst, _, _ in self.run_q("Q7"):
            self.assertGreaterEqual(burst, 4)

    def test_deciles_sum_to_100_percent(self):
        self.assertAlmostEqual(float(sum(r[3] for r in self.run_q("Q9"))), 100.0, delta=0.5)

    def test_streaks_sorted_descending(self):
        days = [r[3] for r in self.run_q("Q4")]
        self.assertEqual(days, sorted(days, reverse=True))
        self.assertGreaterEqual(days[0], 5)


class TriggerTests(unittest.TestCase):
    def setUp(self):
        self.conn = build()
        self.addCleanup(self.conn.close)
        self.uid = self.conn.execute("SELECT user_id FROM accounts LIMIT 1").fetchone()[0]

    def balance(self):
        return self.conn.execute("SELECT balance FROM accounts WHERE user_id=%s", (self.uid,)).fetchone()[0]

    def insert(self, amount, status="SUCCESS"):
        cur = self.conn.execute(
            "INSERT INTO transactions (user_id, merchant_id, amount, status, created_at) "
            "VALUES (%s,1,%s,%s, '2026-07-01 10:00:00') RETURNING txn_id",
            (self.uid, amount, status))
        return cur.fetchone()[0]

    def test_debit_updates_balance_and_audit(self):
        before = self.balance()
        txn = self.insert(100)
        self.assertEqual(self.balance(), before - 100)
        row = self.conn.execute("SELECT action, amount FROM audit_log WHERE txn_id=%s", (txn,)).fetchone()
        self.assertEqual(row, ("DEBIT", Decimal("100.00")))

    def test_insufficient_balance_is_rejected(self):
        with self.assertRaises(psycopg.errors.CheckViolation):
            self.insert(self.balance() + 1)

    def test_failed_payment_does_not_touch_balance(self):
        before = self.balance()
        self.insert(100, "FAILED")
        self.assertEqual(self.balance(), before)

    def test_refund_credits_balance_back(self):
        before = self.balance()
        txn = self.insert(250)
        self.conn.execute("UPDATE transactions SET status='REFUNDED' WHERE txn_id=%s", (txn,))
        self.assertEqual(self.balance(), before)
        actions = [r[0] for r in self.conn.execute(
            "SELECT action FROM audit_log WHERE txn_id=%s ORDER BY audit_id", (txn,))]
        self.assertEqual(actions, ["DEBIT", "REFUND"])

    def test_history_cannot_be_rewritten(self):
        txn = self.insert(100, "FAILED")
        for sql in ("UPDATE transactions SET status='SUCCESS' WHERE txn_id=%s",
                    "UPDATE transactions SET amount=1 WHERE txn_id=%s",
                    "DELETE FROM transactions WHERE txn_id=%s"):
            with self.assertRaises(psycopg.errors.CheckViolation):
                self.conn.execute(sql, (txn,))

    def test_concurrent_payments_cannot_overspend(self):
        self.conn.execute("UPDATE accounts SET balance=500 WHERE user_id=%s", (self.uid,))

        def pay(_):
            with psycopg.connect(DSN, autocommit=True, options="-c search_path=fintech") as c:
                try:
                    c.execute("INSERT INTO transactions (user_id, merchant_id, amount, status) "
                              "VALUES (%s,1,100,'SUCCESS')", (self.uid,))
                    return True
                except psycopg.errors.CheckViolation:
                    return False

        with ThreadPoolExecutor(20) as pool:
            results = list(pool.map(pay, range(20)))
        self.assertEqual(sum(results), 5)
        self.assertEqual(self.balance(), 0)

    def test_index_is_used_for_user_time_lookup(self):
        self.conn.execute("SET enable_seqscan = off")
        rows = self.conn.execute(
            "EXPLAIN SELECT * FROM transactions WHERE user_id=5 AND created_at > '2025-06-01'").fetchall()
        self.assertIn("idx_txn_user_time", " ".join(r[0] for r in rows))


if __name__ == "__main__":
    unittest.main()
