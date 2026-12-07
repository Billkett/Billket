-- Additive migration (release 1.0.21): one invoice series per phone.
CREATE TABLE IF NOT EXISTS "InvoiceSeries" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "businessId" TEXT NOT NULL,
  "deviceId" TEXT NOT NULL,
  "code" TEXT NOT NULL,
  "createdAt" DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE UNIQUE INDEX IF NOT EXISTS "InvoiceSeries_businessId_deviceId_key" ON "InvoiceSeries"("businessId", "deviceId");
CREATE UNIQUE INDEX IF NOT EXISTS "InvoiceSeries_businessId_code_key" ON "InvoiceSeries"("businessId", "code");
