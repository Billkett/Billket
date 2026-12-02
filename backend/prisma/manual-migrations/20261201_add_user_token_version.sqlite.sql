-- Additive migration: preserve existing users and sessions at version 0.
ALTER TABLE "User"
ADD COLUMN tokenVersion INTEGER NOT NULL DEFAULT 0;
