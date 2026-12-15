-- Login / OTP / registration attempt counters shared by all API servers.
-- New table only; no existing table or row is changed.
CREATE TABLE "RateLimitBucket" (
    "key" TEXT NOT NULL,
    "count" INTEGER NOT NULL DEFAULT 0,
    "firstAttempt" TIMESTAMP(3) NOT NULL,
    "blockedUntil" TIMESTAMP(3),
    CONSTRAINT "RateLimitBucket_pkey" PRIMARY KEY ("key")
);
CREATE INDEX "RateLimitBucket_firstAttempt_idx" ON "RateLimitBucket"("firstAttempt");
