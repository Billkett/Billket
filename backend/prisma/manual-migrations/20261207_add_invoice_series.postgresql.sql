-- Additive migration (release 1.0.21): one invoice series per phone, so bill
-- numbers never clash between phones and are never renumbered.
-- Creates a new table only. Safe to run more than once. No data is modified or removed.
CREATE TABLE IF NOT EXISTS "InvoiceSeries" (
  "id" TEXT NOT NULL,
  "businessId" TEXT NOT NULL,
  "deviceId" TEXT NOT NULL,
  "code" TEXT NOT NULL,
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "InvoiceSeries_pkey" PRIMARY KEY ("id")
);
CREATE UNIQUE INDEX IF NOT EXISTS "InvoiceSeries_businessId_deviceId_key" ON "InvoiceSeries"("businessId", "deviceId");
CREATE UNIQUE INDEX IF NOT EXISTS "InvoiceSeries_businessId_code_key" ON "InvoiceSeries"("businessId", "code");
