-- Renew about half of the lapsed SAMPLE members:  psql -v gym=1 -f renew-some.sql
-- Mirrors payments.CollectPayment: a paid payment, a renewal linked to it, and
-- the member's expiry moved to today + plan duration. An existing overdue due is
-- settled instead of adding a second payment. 'only' names are always included.
\set ON_ERROR_STOP on
BEGIN;
CREATE TEMP TABLE picked ON COMMIT DROP AS
SELECT id, membership_plan_id AS plan_id, expiry_date AS old_expiry, row_number() OVER () AS n
FROM (
  SELECT m.* FROM members m
  WHERE m.gym_id = :gym AND m.deleted_at IS NULL AND m.notes = 'Sample data'
    AND m.expiry_date < CURRENT_DATE
  ORDER BY (m.first_name = 'Amrit' AND m.last_name = 'Randhawa') DESC, m.expiry_date DESC
  LIMIT (SELECT ceil(count(*) / 2.0) FROM members WHERE gym_id = :gym AND deleted_at IS NULL
         AND notes = 'Sample data' AND expiry_date < CURRENT_DATE)
  FOR UPDATE
) m;

DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM picked) THEN RAISE NOTICE 'nothing to renew'; END IF; END $$;

SELECT set_config('moka.gym', :'gym', true);
DO $$
DECLARE r record; pay_id bigint; price bigint; days int; owner_id bigint; mode text; g bigint := current_setting('moka.gym')::bigint;
BEGIN
  SELECT id INTO owner_id FROM users WHERE gym_id = g AND role = 'owner' ORDER BY id LIMIT 1;
  FOR r IN SELECT * FROM picked ORDER BY n LOOP
    SELECT price_in_paise, duration_days INTO price, days FROM membership_plans WHERE id = r.plan_id AND gym_id = g;
    mode := CASE WHEN r.n % 2 = 0 THEN 'cash' ELSE 'upi' END;
    SELECT id INTO pay_id FROM payments WHERE gym_id = g AND member_id = r.id AND status = 'overdue' ORDER BY id LIMIT 1;
    IF pay_id IS NULL THEN
      INSERT INTO payments (gym_id, member_id, plan_id, amount_in_paise, status, payment_mode, paid_date, collected_by_user_id, notes)
      VALUES (g, r.id, r.plan_id, price, 'paid', mode, CURRENT_DATE, owner_id, 'Sample data') RETURNING id INTO pay_id;
    ELSE
      UPDATE payments SET status = 'paid', payment_mode = mode, paid_date = CURRENT_DATE, amount_in_paise = price,
             collected_by_user_id = owner_id, updated_at = now() WHERE id = pay_id;
    END IF;
    INSERT INTO renewals (gym_id, member_id, plan_id, amount_paid_in_paise, old_expiry_date, new_expiry_date, renewal_date, renewed_by_user_id, notes, payment_id)
    VALUES (g, r.id, r.plan_id, price, r.old_expiry, CURRENT_DATE + days, CURRENT_DATE, owner_id, 'Sample data', pay_id);
    UPDATE members SET expiry_date = CURRENT_DATE + days, status = 'active', updated_at = now() WHERE id = r.id;
  END LOOP;
END $$;

SELECT m.first_name || ' ' || m.last_name AS renewed, p.old_expiry, m.expiry_date AS new_expiry,
       y.payment_mode, y.amount_in_paise / 100 AS rupees
FROM picked p JOIN members m ON m.id = p.id
JOIN renewals x ON x.member_id = m.id AND x.renewal_date = CURRENT_DATE
JOIN payments y ON y.id = x.payment_id ORDER BY p.n;
COMMIT;
