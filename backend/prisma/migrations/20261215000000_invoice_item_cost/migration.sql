-- Cost of each bill line at the time of sale (paise), sent by phones from 1.0.24.
-- Additive and nullable: existing rows are untouched.
ALTER TABLE "InvoiceItem" ADD COLUMN "cost" INTEGER;
