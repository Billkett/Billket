-- Additive migration (2026-12-10): Terms acceptance, privacy request log and
-- retained payment records. SQLite has no ADD COLUMN IF NOT EXISTS: run once.
ALTER TABLE "User" ADD COLUMN "termsVersion" TEXT;
ALTER TABLE "User" ADD COLUMN "termsAcceptedAt" DATETIME;

CREATE TABLE IF NOT EXISTS "PrivacyRequest" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "kind" TEXT NOT NULL,
  "channel" TEXT NOT NULL DEFAULT 'app',
  "status" TEXT NOT NULL,
  "userId" TEXT,
  "subjectHash" TEXT NOT NULL,
  "businessCount" INTEGER NOT NULL DEFAULT 0,
  "retainedPaymentCount" INTEGER NOT NULL DEFAULT 0,
  "errorCode" TEXT,
  "createdAt" DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  "completedAt" DATETIME
);
CREATE INDEX IF NOT EXISTS "PrivacyRequest_status_createdAt_idx" ON "PrivacyRequest"("status", "createdAt");
CREATE INDEX IF NOT EXISTS "PrivacyRequest_subjectHash_idx" ON "PrivacyRequest"("subjectHash");

CREATE TABLE IF NOT EXISTS "RetainedPaymentRecord" (
  "id" TEXT NOT NULL PRIMARY KEY,
  "orderId" TEXT NOT NULL,
  "paymentId" TEXT,
  "tier" TEXT NOT NULL,
  "amount" INTEGER NOT NULL,
  "currency" TEXT NOT NULL DEFAULT 'INR',
  "orderedAt" DATETIME NOT NULL,
  "paidAt" DATETIME,
  "buyerGstin" TEXT,
  "buyerName" TEXT,
  "buyerState" TEXT,
  "retainUntil" DATETIME NOT NULL,
  "retainedAt" DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE UNIQUE INDEX IF NOT EXISTS "RetainedPaymentRecord_orderId_key" ON "RetainedPaymentRecord"("orderId");
CREATE INDEX IF NOT EXISTS "RetainedPaymentRecord_retainUntil_idx" ON "RetainedPaymentRecord"("retainUntil");
