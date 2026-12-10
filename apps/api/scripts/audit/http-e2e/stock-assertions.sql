\pset pager off
\set ON_ERROR_STOP on
BEGIN READ ONLY;
DO $$ BEGIN
  IF current_database() <> 'daleventa_uat_local' THEN
    RAISE EXCEPTION 'Disposable local fixture database required';
  END IF;
END $$;
SELECT 'SALES=' || count(*) FROM "Sale" WHERE client_request_id = :'rid';
SELECT 'ITEMS=' || count(*) FROM "SaleItem" i JOIN "Sale" s ON s.id = i."saleId" WHERE s.client_request_id = :'rid';
SELECT 'INVENTORY_MOVES=' || count(*) FROM inventory_movements m WHERE m.product_id = :'product' AND m.source_id IN (SELECT id FROM "Sale" WHERE client_request_id = :'rid');
SELECT 'ECF_DOCS=' || count(*) FROM ecf_electronic_documents d JOIN "Sale" s ON s.id = d.source_id WHERE s.client_request_id = :'rid';
SELECT 'STOCK=' || stock FROM "Product" WHERE id = :'product';
COMMIT;
