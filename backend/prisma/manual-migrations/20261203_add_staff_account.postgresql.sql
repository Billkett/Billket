-- Additive migration (release 1.0.18): staff who sign in on their own phone.
-- Creates a new table only; no existing table or row is changed.
CREATE TABLE IF NOT EXISTS "StaffAccount" (
  "id"           TEXT PRIMARY KEY,
  "businessId"   TEXT NOT NULL,
  "syncUid"      TEXT,
  "localId"      INTEGER,
  "name"         TEXT NOT NULL,
  "phone"        TEXT NOT NULL,
  "role"         TEXT NOT NULL DEFAULT 'cashier',
  "roleTitle"    TEXT,
  "permissions"  TEXT,
  "pinHash"      TEXT,
  "isActive"     BOOLEAN NOT NULL DEFAULT TRUE,
  "tokenVersion" INTEGER NOT NULL DEFAULT 0,
  "createdAt"    TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP,
  "updatedAt"    TIMESTAMP(3) NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE UNIQUE INDEX IF NOT EXISTS "StaffAccount_businessId_phone_key" ON "StaffAccount"("businessId", "phone");
CREATE INDEX IF NOT EXISTS "StaffAccount_phone_idx" ON "StaffAccount"("phone");
