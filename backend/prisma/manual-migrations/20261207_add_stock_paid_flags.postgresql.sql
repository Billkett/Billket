-- Additive (release 1.0.21): server keeps product stock and bill paid amounts current.
-- New columns default to false, so records synced before this change are never re-applied.
-- No existing data is changed. Safe to run again.
ALTER TABLE "Invoice" ADD COLUMN IF NOT EXISTS "stockApplied" BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE "Expense" ADD COLUMN IF NOT EXISTS "stockApplied" BOOLEAN NOT NULL DEFAULT false;
ALTER TABLE "Payment" ADD COLUMN IF NOT EXISTS "invoicesApplied" BOOLEAN NOT NULL DEFAULT false;
