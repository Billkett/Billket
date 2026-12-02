-- Additive migration for multi-device sync: a nullable global record id per synced table.
-- Existing rows keep NULL and are matched by their legacy id until a phone adopts a uid.
-- Safe to run more than once. No data is modified or removed.
BEGIN;
ALTER TABLE "Customer" ADD COLUMN IF NOT EXISTS "syncUid" TEXT;
CREATE UNIQUE INDEX IF NOT EXISTS "Customer_businessId_syncUid_key" ON "Customer"("businessId", "syncUid");
ALTER TABLE "Supplier" ADD COLUMN IF NOT EXISTS "syncUid" TEXT;
CREATE UNIQUE INDEX IF NOT EXISTS "Supplier_businessId_syncUid_key" ON "Supplier"("businessId", "syncUid");
ALTER TABLE "Product" ADD COLUMN IF NOT EXISTS "syncUid" TEXT;
CREATE UNIQUE INDEX IF NOT EXISTS "Product_businessId_syncUid_key" ON "Product"("businessId", "syncUid");
ALTER TABLE "Invoice" ADD COLUMN IF NOT EXISTS "syncUid" TEXT;
CREATE UNIQUE INDEX IF NOT EXISTS "Invoice_businessId_syncUid_key" ON "Invoice"("businessId", "syncUid");
ALTER TABLE "Payment" ADD COLUMN IF NOT EXISTS "syncUid" TEXT;
CREATE UNIQUE INDEX IF NOT EXISTS "Payment_businessId_syncUid_key" ON "Payment"("businessId", "syncUid");
ALTER TABLE "Expense" ADD COLUMN IF NOT EXISTS "syncUid" TEXT;
CREATE UNIQUE INDEX IF NOT EXISTS "Expense_businessId_syncUid_key" ON "Expense"("businessId", "syncUid");
ALTER TABLE "StockMove" ADD COLUMN IF NOT EXISTS "syncUid" TEXT;
CREATE UNIQUE INDEX IF NOT EXISTS "StockMove_businessId_syncUid_key" ON "StockMove"("businessId", "syncUid");
ALTER TABLE "BankAccount" ADD COLUMN IF NOT EXISTS "syncUid" TEXT;
CREATE UNIQUE INDEX IF NOT EXISTS "BankAccount_businessId_syncUid_key" ON "BankAccount"("businessId", "syncUid");
ALTER TABLE "Cheque" ADD COLUMN IF NOT EXISTS "syncUid" TEXT;
CREATE UNIQUE INDEX IF NOT EXISTS "Cheque_businessId_syncUid_key" ON "Cheque"("businessId", "syncUid");
COMMIT;
