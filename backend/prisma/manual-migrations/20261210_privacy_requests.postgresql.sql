-- Superseded by ../migrations/20261210000000_privacy_requests/migration.sql.
-- Kept as a historical reference only. Do not apply separately.
-- Additive migration (2026-12-10): Terms acceptance, privacy request log and
-- retained payment records for account deletion.
ALTER TABLE "User" ADD COLUMN IF NOT EXISTS "termsVersion" TEXT;
ALTER TABLE "User" ADD COLUMN IF NOT EXISTS "termsAcceptedAt" TIMESTAMP(3);

CREATE TABLE IF NOT EXISTS "PrivacyRequest" (
  "id" TEXT NOT NULL,
  "kind" TEXT NOT NULL,
  "channel" TEXT NOT NULL DEFAULT 'app',
  "status" TEXT NOT NULL,
  "userId" TEXT,
  "subjectHash" TEXT NOT NULL,
  "businessCount" INTEGER NOT NULL DEFAULT 0,
  "retainedPaymentCount" INTEGER NOT NULL DEFAULT 0,
  "errorCode" TEXT,
  "createdAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  "completedAt" TIMESTAMP(3),
  CONSTRAINT "PrivacyRequest_pkey" PRIMARY KEY ("id")
);
CREATE INDEX IF NOT EXISTS "PrivacyRequest_status_createdAt_idx" ON "PrivacyRequest"("status", "createdAt");
CREATE INDEX IF NOT EXISTS "PrivacyRequest_subjectHash_idx" ON "PrivacyRequest"("subjectHash");

CREATE TABLE IF NOT EXISTS "RetainedPaymentRecord" (
  "id" TEXT NOT NULL,
  "orderId" TEXT NOT NULL,
  "paymentId" TEXT,
  "tier" TEXT NOT NULL,
  "amount" INTEGER NOT NULL,
  "currency" TEXT NOT NULL DEFAULT 'INR',
  "orderedAt" TIMESTAMP(3) NOT NULL,
  "paidAt" TIMESTAMP(3),
  "buyerGstin" TEXT,
  "buyerName" TEXT,
  "buyerState" TEXT,
  "retainUntil" TIMESTAMP(3) NOT NULL,
  "retainedAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT "RetainedPaymentRecord_pkey" PRIMARY KEY ("id")
);
CREATE UNIQUE INDEX IF NOT EXISTS "RetainedPaymentRecord_orderId_key" ON "RetainedPaymentRecord"("orderId");
CREATE INDEX IF NOT EXISTS "RetainedPaymentRecord_retainUntil_idx" ON "RetainedPaymentRecord"("retainUntil");
