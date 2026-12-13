-- Immutable initial checkout evidence; existing sales stay unchanged.
ALTER TABLE "Sale" ADD COLUMN "initial_request_snapshot" JSONB;
