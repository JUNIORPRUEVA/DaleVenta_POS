\pset pager off
\set ON_ERROR_STOP on
BEGIN;
DO $$ BEGIN
  IF current_database() <> 'daleventa_uat_local' THEN
    RAISE EXCEPTION 'Disposable local fixture database required';
  END IF;
END $$;
\echo === USER ===
SELECT id, email, role FROM users WHERE email = 'uat.admin@daleventa.local';
\echo === WAREHOUSE / TERMINAL ===
SELECT w.id AS warehouse_id, t.id AS terminal_id
FROM warehouses w
JOIN terminals t ON t.company_id = w.company_id AND t.code = 'UAT-POS'
WHERE w.company_id = (SELECT id FROM companies WHERE slug = 'uat-uom-enabled') AND w.code = 'UAT-DEFAULT';
\echo === PRODUCTS ===
SELECT p.id, p.nombre, p.stock, COALESCE((SELECT sum(ws.quantity) FROM warehouse_stocks ws WHERE ws.product_id = p.id), 0) AS warehouse_total
FROM "Product" p WHERE p.company_id = (SELECT id FROM companies WHERE slug = 'uat-uom-enabled') ORDER BY p.nombre LIMIT 6;
\echo === SESION CAJA ===
INSERT INTO cash_sessions (id, company_id, "openedByUserId", "openedAt", "initialAmount", status, "createdAt", "updatedAt", terminal_id, terminal_name_snapshot, terminal_code_snapshot)
SELECT '55555555-5555-4555-8555-555555555555'::uuid, w.company_id, (SELECT id FROM users WHERE email = 'uat.admin@daleventa.local'), now(), 0, 'OPEN', now(), now(), t.id, t.name, t.code
FROM warehouses w JOIN terminals t ON t.company_id = w.company_id AND t.code = 'UAT-POS'
WHERE w.company_id = (SELECT id FROM companies WHERE slug = 'uat-uom-enabled') AND w.code = 'UAT-DEFAULT'
ON CONFLICT (id) DO NOTHING;
SELECT id, status FROM cash_sessions WHERE id = '55555555-5555-4555-8555-555555555555';
COMMIT;
