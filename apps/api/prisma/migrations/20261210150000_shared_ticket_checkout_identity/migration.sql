-- Additive identity only. Historical sales retain NULL; no financial backfill.
ALTER TABLE "Sale" ADD COLUMN "pos_ticket_id" VARCHAR(128);
CREATE UNIQUE INDEX "sales_company_pos_ticket_key"
ON "Sale" ("company_id", "pos_ticket_id");
