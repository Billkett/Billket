-- GST rates such as 0.25% (rough diamonds / precious stones).
-- Widens the rate from a whole number to a decimal. Every existing rate
-- (0, 5, 12, 18, 28 ...) keeps exactly the same value; nothing is removed.
ALTER TABLE "Product" ALTER COLUMN "gstRate" SET DATA TYPE DOUBLE PRECISION;
ALTER TABLE "InvoiceItem" ALTER COLUMN "gstRate" SET DATA TYPE DOUBLE PRECISION;
ALTER TABLE "QuotationItem" ALTER COLUMN "gstRate" SET DATA TYPE DOUBLE PRECISION;
ALTER TABLE "ReturnItem" ALTER COLUMN "gstRate" SET DATA TYPE DOUBLE PRECISION;
