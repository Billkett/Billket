CREATE TABLE IF NOT EXISTS "StaffAccount" (
  "id" TEXT NOT NULL PRIMARY KEY, "businessId" TEXT NOT NULL, "syncUid" TEXT, "localId" INTEGER,
  "name" TEXT NOT NULL, "phone" TEXT NOT NULL, "role" TEXT NOT NULL DEFAULT 'cashier', "roleTitle" TEXT,
  "permissions" TEXT, "pinHash" TEXT, "isActive" BOOLEAN NOT NULL DEFAULT true,
  "tokenVersion" INTEGER NOT NULL DEFAULT 0,
  "createdAt" DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP, "updatedAt" DATETIME NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS "StaffAccount_businessId_phone_key" ON "StaffAccount"("businessId", "phone");
CREATE INDEX IF NOT EXISTS "StaffAccount_phone_idx" ON "StaffAccount"("phone");
