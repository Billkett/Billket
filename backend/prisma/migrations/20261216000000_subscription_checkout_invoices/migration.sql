-- Additive only: new columns and one new table. Nothing is changed or dropped.
ALTER TABLE "Business" ADD COLUMN "referredBy" TEXT;
ALTER TABLE "SubscriptionOrder" ADD COLUMN "customerGstin" TEXT;
ALTER TABLE "SubscriptionOrder" ADD COLUMN "referredBy" TEXT;

CREATE TABLE "SubscriptionInvoice" (
    "id" TEXT NOT NULL,
    "number" TEXT NOT NULL,
    "orderId" TEXT NOT NULL,
    "businessId" TEXT NOT NULL,
    "paymentId" TEXT,
    "tier" TEXT NOT NULL,
    "planName" TEXT NOT NULL,
    "baseInPaise" INTEGER NOT NULL,
    "gstInPaise" INTEGER NOT NULL,
    "totalInPaise" INTEGER NOT NULL,
    "gstRatePercent" DOUBLE PRECISION NOT NULL DEFAULT 18,
    "customerName" TEXT NOT NULL,
    "customerEmail" TEXT,
    "customerGstin" TEXT,
    "issuedAt" TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
    "emailStatus" TEXT NOT NULL DEFAULT 'pending',
    "emailedAt" TIMESTAMP(3),
    "emailError" TEXT,

    CONSTRAINT "SubscriptionInvoice_pkey" PRIMARY KEY ("id")
);

CREATE UNIQUE INDEX "SubscriptionInvoice_number_key" ON "SubscriptionInvoice"("number");
CREATE UNIQUE INDEX "SubscriptionInvoice_orderId_key" ON "SubscriptionInvoice"("orderId");
CREATE INDEX "SubscriptionInvoice_businessId_idx" ON "SubscriptionInvoice"("businessId");
CREATE INDEX "SubscriptionInvoice_issuedAt_idx" ON "SubscriptionInvoice"("issuedAt");

ALTER TABLE "SubscriptionInvoice" ADD CONSTRAINT "SubscriptionInvoice_orderId_fkey" FOREIGN KEY ("orderId") REFERENCES "SubscriptionOrder"("id") ON DELETE RESTRICT ON UPDATE CASCADE;
