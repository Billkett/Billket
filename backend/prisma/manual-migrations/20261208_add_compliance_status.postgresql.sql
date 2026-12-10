-- Superseded by the 1.0.22 Prisma baseline at ../migrations/0_init/migration.sql.
-- Kept as a historical reference only. Do not apply separately on top of that baseline.
-- Additive: e-invoice / e-way bill status, cancellation and transport details on each bill.
-- Needed by the web GST screen and the server's e-invoice/e-way bill routes (generate, cancel, slip).
-- Every column is optional (NULL); no existing data is changed. Safe to run again.
-- NOT YET APPLIED to the live database: run only after review, with a backup first.
ALTER TABLE "Invoice" ADD COLUMN IF NOT EXISTS "einvoiceStatus" TEXT;
ALTER TABLE "Invoice" ADD COLUMN IF NOT EXISTS "einvoiceCancelledAt" TIMESTAMP(3);
ALTER TABLE "Invoice" ADD COLUMN IF NOT EXISTS "einvoiceCancelReason" TEXT;
ALTER TABLE "Invoice" ADD COLUMN IF NOT EXISTS "einvoiceCancelRemarks" TEXT;
ALTER TABLE "Invoice" ADD COLUMN IF NOT EXISTS "ewbStatus" TEXT;
ALTER TABLE "Invoice" ADD COLUMN IF NOT EXISTS "ewbDate" TEXT;
ALTER TABLE "Invoice" ADD COLUMN IF NOT EXISTS "ewbCancelledAt" TIMESTAMP(3);
ALTER TABLE "Invoice" ADD COLUMN IF NOT EXISTS "ewbCancelReason" TEXT;
ALTER TABLE "Invoice" ADD COLUMN IF NOT EXISTS "ewbCancelRemarks" TEXT;
ALTER TABLE "Invoice" ADD COLUMN IF NOT EXISTS "vehicleNumber" TEXT;
ALTER TABLE "Invoice" ADD COLUMN IF NOT EXISTS "ewbDistanceKm" INTEGER;
ALTER TABLE "Invoice" ADD COLUMN IF NOT EXISTS "ewbTransportMode" TEXT;
ALTER TABLE "Invoice" ADD COLUMN IF NOT EXISTS "transporterName" TEXT;
ALTER TABLE "Invoice" ADD COLUMN IF NOT EXISTS "transporterId" TEXT;
ALTER TABLE "Invoice" ADD COLUMN IF NOT EXISTS "transDocNo" TEXT;
-- Bills that already have an IRN / e-way bill are active.
UPDATE "Invoice" SET "einvoiceStatus" = 'ACT' WHERE "irn" IS NOT NULL AND "einvoiceStatus" IS NULL;
UPDATE "Invoice" SET "ewbStatus" = 'ACT' WHERE "ewbNo" IS NOT NULL AND "ewbStatus" IS NULL;

-- Additive: a new table with each phone's last sync state (pending changes,
-- last seen), used to ask the user to connect a phone that has offline bills.
CREATE TABLE IF NOT EXISTS "DeviceSyncStatus" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "businessId" TEXT NOT NULL,
  "deviceId" TEXT NOT NULL,
  "deviceName" TEXT,
  "platform" TEXT,
  "appVersion" TEXT,
  "pendingCount" INTEGER NOT NULL DEFAULT 0,
  "failedCount" INTEGER NOT NULL DEFAULT 0,
  "lastError" TEXT,
  "oldestPendingAt" TIMESTAMP(3),
  "appState" TEXT NOT NULL DEFAULT 'active',
  "lastSyncAt" TIMESTAMP(3),
  "lastSeenAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE UNIQUE INDEX IF NOT EXISTS "DeviceSyncStatus_businessId_deviceId_key" ON "DeviceSyncStatus"("businessId", "deviceId");
CREATE INDEX IF NOT EXISTS "DeviceSyncStatus_businessId_lastSeenAt_idx" ON "DeviceSyncStatus"("businessId", "lastSeenAt");
