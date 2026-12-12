CREATE INDEX idx_txn_user_time ON transactions(user_id, created_at);
CREATE INDEX idx_txn_merchant ON transactions(merchant_id);
CREATE INDEX idx_events_user_ts ON events(user_id, ts);
CREATE INDEX idx_users_referred ON users(referred_by);
