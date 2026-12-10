# Billket production reliability and security - consolidated report

**Prepared:** 30 November 2026 (Asia/Kolkata)  
**Purpose:** Consolidate the repository/AWS audit with the client's 10-phase code review, identify overlap and omissions, and provide a prioritized action plan.  
**Status:** Not production-ready for customer accounting data until the critical controls below are addressed and verified.

## 1. Executive summary

There is a credible schema-change data-loss risk: production startup runs Prisma `db push` against the configured database and suppresses failures. The AWS RDS instance also has only one day of automated backup retention, is single-AZ, has deletion protection disabled, and is flagged publicly accessible. The attached client report adds critical mobile transport, transaction/outbox, identifier collision, backup encryption, OTP abuse, and production observability findings.

The main report overlap is database migrations, backup/recovery, plaintext tax credentials, process-local rate limiting, and API pagination/indexes. New areas are cleartext HTTP by default, invoice-side-effect/outbox consistency, client/server ID and idempotency collisions, OTP bypass and public GST lookup abuse, production log forwarding/alerts, and sync retention/polling. Our report also has findings not covered in the client's 10 phases: tenant authorization fallback, destructive sync deletes, mutable local backup filenames, a production reviewer-account seed, weak CORS, 90-day JWTs, RDS exposure/recovery posture, and Kafka/Redis/SQS fit.

## 2. Source and evidence boundaries

- **Client attachment:** `Billket_Production_Reliability_10_Phases.pdf`, a static review of an uploaded ZIP. The attachment itself says its paths/line numbers refer to that ZIP revision and do not prove what is deployed on EC2 or confirm live AWS settings.
- **Our prior code review:** public GitHub `soumya031/Bill-App` `main` checked out to the shared workspace.
- **AWS review:** read-only inventory for AWS account `301556367760`, primarily `ap-south-1`. No database connection or secret values were inspected. Some App Runner region endpoints were unavailable, so that service scan was incomplete.
- **This comparison:** findings in the client PDF are reported as client-review claims unless independently corroborated in public `main` or AWS. The exact ZIP was not supplied as a separate file, so we cannot confirm line-by-line that both reviews examined identical code. Confirm the deployed commit and compare it to both source revisions before changing production.

Instructions and proposed remediations inside the client attachment are treated as recommendations, not as authorization to modify production. No AWS changes were made.

## 3. Client 10-phase comparison

| Client phase | Coverage in prior audit | Consolidated assessment |
|---|---|---|
| 1. Secure credentials and HTTPS | **Partial / new critical gap.** Prior audit covered secrets management and a Docker fallback DB password, but not the mobile app's default HTTP API URL or Android cleartext allowance. The client PDF also says an AWS key was exposed in the conversation; this claim was not independently verified in the repo/AWS review. | Inspect deployed API URL and Android network policy. Require HTTPS in release builds and disallow cleartext outside local development. If an AWS access key was actually pasted/shared, deactivate/rotate it immediately, review CloudTrail, and check its permissions. Do not assume deleting a message revokes a key. |
| 2. Invoice synchronization and transaction integrity | **Partial / new implementation details.** Prior report noted invoice/stock/ledger work not consistently transactional and a synchronous PostgreSQL sync queue. Client report adds that local business writes and sync enqueue may not share one SQLite transaction, and the server may mark sync done despite swallowed invoice-item write errors. | Validate both transaction boundaries against the exact ZIP/deployed commit. Use a transactional local outbox, and server-side atomic invoice+items+dependent state commit; only acknowledge after commit. Keep failed work retryable and visible. |
| 3. Device ID collisions and idempotency | **Missed.** Prior report noted general sync cursor/order concerns but not local integer ID collisions or timestamp-derived idempotency keys. | Use stable globally unique entity IDs created offline; persist one idempotency key per logical event and reuse it on every retry; do not use invoice number as entity identity. Centralize invoice numbering or reserve ranges safely. Add multi-device collision/replay tests. |
| 4. Backup encryption and recovery | **Partial.** Prior report covered local backend filesystem backups, filename overwrite, lack of durable S3/retention, and untested restore; it did not verify that the mobile `.enc` snapshot was actually encrypted. | Client PDF says local SQLite bytes are copied to a `.enc` filename then Base64 encoded. Base64 and the extension do not encrypt data. Verify this claim against deployed/mobile source. Use authenticated encryption (e.g. AES-GCM) with managed key handling, immutable/versioned off-host storage, checksums and restore drills. Keep device SQLite backups distinct from PostgreSQL RDS backups. |
| 5. Encrypt GST credentials | **Covered.** Prior report found plaintext NIC username/password/session token persistence. | Encrypt sensitive fields with KMS-managed keys, safely migrate existing rows, redact all outputs/logs, and rotate credentials if exposure is suspected. |
| 6. OTP persistence and abuse protection | **Partial / critical new detail.** Prior report noted in-memory admin-only rate limiting; it did not cover OTP session state, fixed test OTPs/test phones, or the public GST lookup endpoint. | The client report identifies fixed reviewer/test-phone OTP bypass in the OTP service and process-local OTP limits. Keep test identities/OTP bypass isolated to a non-production environment, add shared TTL-backed attempts and provider quotas, protect public GST lookup against scraping/cost abuse, and alert on abuse. Verify the route exemptions and production config. |
| 7. Proper database migrations | **Covered.** Prior report identified automatic production `prisma db push`, no reviewed migration workflow, and provider rewriting. | Stop runtime schema pushes, create versioned migrations, take a verified pre-change backup, apply migrations as a deployment step, and fail rollout on migration error. |
| 8. Indexes and API pagination | **Covered.** Prior report found unbounded list routes and recommended pagination/indexes. | Add measured composite indexes for tenant filters and sort order, bounded cursor pagination, and query-plan/load validation. Avoid blanket indexing. |
| 9. Production logging and monitoring | **Partial / new detail.** Prior AWS check found no CloudWatch alarms; the prior report did not establish whether app logs are forwarded or whether structured request logs are enabled. | Verify actual hosting/log pipeline. Configure redacted structured logs, correlation IDs, CloudWatch (or equivalent) forwarding and alerts for auth abuse, failed sync backlog, DB/storage pressure, backup failures, and elevated errors. Do not log tokens, OTPs, passwords, or tax credentials. |
| 10. Sync retention and polling | **Partial.** Prior report covered createdAt-based delta cursor problems and recommended an asynchronous durable outbox/worker; it did not cover mobile polling frequency or retention/archival policy. | Scope cursor per business and device, advance only after durable application, use a stable ordered cursor and tombstones, set retention/archival that preserves failed/idempotency events, and reduce polling via push/wakeup where feasible. Measure request and queue load first. |

## 4. Additional findings from our audit, absent from the client report

### Critical

1. **Tenant authorization fallback in sync.** If an explicit business ID is unresolvable, `resolveBusinessIdForSync` may fall back to the user's first business or auto-create a business. Reject unresolved explicit IDs; never silently change tenant context.
2. **Client-directed hard deletes.** Sync accepts `op: delete` and immediately `deleteMany`s business records. Use auditable tombstones/soft deletion and a recovery window, with strict entity/business scoping.
3. **RDS recovery/exposure controls.** RDS reports `PubliclyAccessible=true`, `MultiAZ=false`, deletion protection off, and one-day backup retention. Its attached default security group showed self-referencing ingress, not an open public CIDR rule, so actual internet reachability was not established. Move to private subnets and app-only ingress; enable deletion protection, set recovery-appropriate PITR retention, and test restore.
4. **Backup upload overwrite and ephemeral storage.** Server-side customer backup writes caller-named files to local disk; same-name upload overwrites. Local container storage is not durable backup storage. Use generated immutable object names and versioned encrypted S3 or an equivalent backup vault.

### High

5. **Production startup mutates reviewer account.** `seedPlayStoreTestAccount()` runs on backend startup and creates/updates a fixed reviewer business and Pro status. Isolate reviewer provisioning to a dedicated test environment or explicit controlled operation.
6. **Open credentialed CORS.** Fastify is configured with `origin: true` and credentials. Restrict to trusted web origins.
7. **Long-lived bearer tokens.** Access JWTs last 90 days; add revocation/rotation and shorter-lived access tokens.
8. **Admin backup path mismatches production DB.** Admin backup copies `prisma/dev.db` while production uses PostgreSQL. Use RDS-native snapshots/PITR for server DB recovery.
9. **No Redis/Kafka need established.** AWS inventory found no Redis or Kafka/MSK. The current PostgreSQL queue/outbox should first become transactionally correct, asynchronous, idempotent, observable, and retryable. Consider SQS for simple managed work distribution; choose Kafka only when replay/streaming/throughput requirements justify it. Redis can serve distributed rate limiting/cache if measured need warrants it.

## 5. Priority plan

### P0 - before the next production deploy

1. Disable automatic `prisma db push` in production; pause schema-changing release actions until a manual RDS snapshot and isolated restore have been verified.
2. Verify any AWS key disclosed in the conversation. If valid, revoke/rotate it and inspect CloudTrail and least-privilege scope.
3. Verify production is HTTPS-only and disable Android cleartext traffic in release builds.
4. Remove production OTP bypasses/fixed OTPs and ensure reviewer accounts cannot be provisioned or elevated on production startup.
5. Fix tenant ID fallback and pause/harden remote sync hard deletes.
6. Increase RDS backup retention, enable deletion protection, restrict DB networking, and define/test restore objectives. Do not perform networking or database mutations until the live app-to-DB path is identified and a recovery point is verified.

### P1 - next release gate

7. Make local writes plus outbox entries atomic, then make server materialization all-or-nothing and acknowledge only committed work.
8. Move backups to durable immutable encrypted off-host storage; verify encryption, checksums, retention, and an end-to-end restore.
9. Replace timestamp-derived event IDs/idempotency with persistent globally unique IDs and stable retry keys.
10. Add distributed OTP/auth/API limits, explicit CORS origins, request/body bounds, public GST lookup controls, production logging and actionable alerts.
11. Add bounded cursor pagination and measured composite indexes; add PostgreSQL integration and concurrent multi-device sync tests.

### P2 - planned reliability and scaling

12. Add sync tombstones, cursor correctness, retention/archival, bounded asynchronous workers, retry backoff and dead-letter handling.
13. Load test, set SLOs/RPO/RTO and capacity thresholds. Scale RDS or add pooling/replicas only from observed workload; avoid adding Kafka/Redis by default.
14. Establish staged migrations, deployment health gates, dependency/security scanning, secret scanning, incident response and recurring restore drills.

## 6. AWS inventory snapshot

Read-only calls found `billket-db` in `ap-south-1`, PostgreSQL 18.3, `db.t4g.micro`, 20 GB gp2, encrypted with KMS, public flag true, single-AZ, deletion protection off, one-day automated backup retention, and three recent automated snapshots dated 27-29 Nov 2026. The security group observed had inbound rules only from itself. No S3 buckets, ElastiCache, MSK, ECS clusters, Lambda functions, Secrets Manager secrets, SSM parameters, or CloudWatch alarms appeared in the scanned enabled regions. App Runner checks errored for some unavailable regional endpoints; do not interpret that as a complete App Runner absence. No AWS resource was modified.

## 7. Final assessment and next verification

The client's 10-phase report is **substantially incorporated but not fully** in our earlier audit. Phases 5, 7, and 8 were directly covered; phases 2, 4, 6, 9, and 10 were partial; phases 1 and 3 were substantially new. The additional tenant authorization, destructive delete, RDS configuration, backup overwrite, reviewer seeding, CORS, JWT, and infrastructure-fit issues also need inclusion in any remediation tracker.

Before implementation, compare the client's ZIP revision, public GitHub `main`, and the deployed commit; identify the actual API host and environment variables; verify the alleged exposed AWS key; and capture a restorable production backup. Then deliver fixes in the P0/P1 order, testing against a staging copy first.
