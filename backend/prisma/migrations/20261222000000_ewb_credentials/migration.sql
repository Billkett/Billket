-- Additive only: the e-way bill portal has its own API user, password and session,
-- kept apart from the e-invoice (NIC IRP) ones. All columns are optional.
ALTER TABLE "Business" ADD COLUMN "ewbUsername" TEXT;
ALTER TABLE "Business" ADD COLUMN "ewbPassword" TEXT;
ALTER TABLE "Business" ADD COLUMN "ewbSessionToken" TEXT;
ALTER TABLE "Business" ADD COLUMN "ewbTokenExpiresAt" TIMESTAMP(3);
