-- Lock the account row, then check the balance. FOR UPDATE makes concurrent payments for the
-- same user wait in line, so two of them can never both spend the same money.
CREATE FUNCTION check_balance() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    available NUMERIC;
BEGIN
    SELECT balance INTO available FROM fintech.accounts WHERE user_id = NEW.user_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No account for user %', NEW.user_id USING ERRCODE = 'check_violation';
    END IF;
    IF available < NEW.amount THEN
        RAISE EXCEPTION 'Insufficient balance' USING ERRCODE = 'check_violation';
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_txn_balance_check BEFORE INSERT ON transactions
    FOR EACH ROW WHEN (NEW.status = 'SUCCESS') EXECUTE FUNCTION check_balance();

-- Move money and write the audit row in the same database transaction as the payment.
CREATE FUNCTION apply_ledger() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        UPDATE fintech.accounts SET balance = balance - NEW.amount WHERE user_id = NEW.user_id;
        INSERT INTO fintech.audit_log (txn_id, user_id, action, amount)
        VALUES (NEW.txn_id, NEW.user_id, 'DEBIT', NEW.amount);
    ELSE
        UPDATE fintech.accounts SET balance = balance + NEW.amount WHERE user_id = NEW.user_id;
        INSERT INTO fintech.audit_log (txn_id, user_id, action, amount)
        VALUES (NEW.txn_id, NEW.user_id, 'REFUND', NEW.amount);
    END IF;
    RETURN NULL;
END $$;

CREATE TRIGGER trg_txn_debit AFTER INSERT ON transactions
    FOR EACH ROW WHEN (NEW.status = 'SUCCESS') EXECUTE FUNCTION apply_ledger();

CREATE TRIGGER trg_txn_refund AFTER UPDATE OF status ON transactions
    FOR EACH ROW WHEN (OLD.status = 'SUCCESS' AND NEW.status = 'REFUNDED') EXECUTE FUNCTION apply_ledger();

-- History is immutable. The only allowed change is a refund of a successful payment.
CREATE FUNCTION guard_history() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP = 'UPDATE'
       AND OLD.status = 'SUCCESS' AND NEW.status = 'REFUNDED'
       AND (NEW.txn_id, NEW.user_id, NEW.merchant_id, NEW.amount, NEW.created_at)
           = (OLD.txn_id, OLD.user_id, OLD.merchant_id, OLD.amount, OLD.created_at) THEN
        RETURN NEW;
    END IF;
    RAISE EXCEPTION 'Transactions are immutable except for refunds' USING ERRCODE = 'check_violation';
END $$;

CREATE TRIGGER trg_txn_immutable BEFORE UPDATE OR DELETE ON transactions
    FOR EACH ROW EXECUTE FUNCTION guard_history();
