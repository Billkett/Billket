# Bill-App technical and production-readiness audit

**Audit date:** 30 November 2026 (Asia/Kolkata)  
**Scope:** Public `main` branch of `soumya031/Bill-App`, plus read-only AWS inventory in account `301556367760`.  
**Status:** Not production-ready for customer accounting data. This is a prioritized code and control-plane review, not a penetration test, live database query, or recovery drill.

## Executive summary

The reported wipe-on-update concern has a concrete cause: the container entrypoint applies Prisma's current model directly to the production DB at every start using `prisma db push`; it suppresses failures and still starts the server. `db push` is not a reviewed migration process and schema changes can involve destructive operations. The checked-in Prisma schema says SQLite, while the production build rewrites it to PostgreSQL. This makes the schema and deployment behavior difficult to reproduce safely.

The AWS account has one PostgreSQL RDS instance (`billket-db`, `ap-south-1`). It is publicly accessible, single-AZ, deletion protection is off, and automated backup retention is one day. The app's local backup routes store files on the backend filesystem, which is ephemeral for managed/container deployments and therefore not a durable backup system. No S3 bucket, Redis, Kafka, ECS cluster, Lambda, App Runner service, Secrets Manager secret, SSM parameter, or CloudWatch alarm was visible in the inventory. App Runner endpoint checks failed in some unsupported regions; this is not proof of a service there. AWS access confirmed identity and resource reads; the DB contents, secret values, app deployment platform, and actual ingress behavior were not inspected.

## Critical: act before the next release/deploy

1. **Remove schema mutation from application startup.** `backend/docker-entrypoint.sh` runs `npx prisma db push --skip-generate` whenever `DATABASE_URL` exists, unless `SKIP_DB_PUSH=true`; it then catches any failure and continues. Disable this path in production immediately. Create and review explicit versioned migrations, apply them as a controlled deployment step, and fail deployment on migration error. Take and verify a pre-migration snapshot; test forward migration and rollback/restore on a production-like copy first. Do not run a proposed fix against live DB until backup and schema state are verified.
2. **RDS exposure and recovery controls.** The DB is `PubliclyAccessible=true`, `MultiAZ=false`, `DeletionProtection=false`, with `BackupRetentionPeriod=1`. The attached default security group only accepts traffic from resources sharing that same group (not `0.0.0.0/0` ingress), so actual internet reachability was not established; nonetheless a public endpoint plus broad same-SG ingress is avoidable exposure. Move DB to private subnets, allow only the app security group on 5432, enable deletion protection and Multi-AZ per availability needs, set retention to at least 7–35 days, and configure cross-account/region copies if required by recovery objectives. Verify point-in-time restore and snapshot restore in a separate DB. Three automated snapshots were visible, latest 29 Nov 2026; this is not enough evidence of a tested recovery process.
3. **Sync delete can erase customer records.** `sync/push` accepts a client-specified `delete` operation; `processSyncItem` materializes it via `deleteMany` on business data. There is no confirmation, tombstone/undo window, soft delete, or durable change journal. Replace immediate deletes with scoped, auditable tombstones; restrict supported entities and prove tenant ownership in each mutation. Add replay/duplicate/order conflict tests and recovery from accidental delete.
4. **Tenant IDOR in sync authorization.** `resolveBusinessIdForSync` rejects another owner's business only when that business exists, but if the supplied ID is nonexistent it falls through to the user's own first business (or auto-creates one). That means a sync request carrying an invalid/cross-tenant ID can be materialized under a different tenant; reject every unresolved explicit ID rather than silently selecting another business.
5. **Customer cloud backups can overwrite and are stored on local disk.** Tenant backup upload accepts a caller-provided filename and writes directly to that path under the tenant directory; re-uploading the same name overwrites the prior copy. There is no checksum verification, size limit at route level, retention, encryption-at-rest guarantee, durable S3 storage, or audit event for delete. Use generated immutable object keys in S3 with versioning, SSE-KMS, lifecycle/retention, checksum verification, per-tenant IAM/prefix authorization, and bounded upload sizes. Test restores. The Android restore overwrites the live SQLite file; the pre-restore safety copy is in a temporary directory with a fixed name and no verified recovery path.
6. **Live admin credentials are not confirmed secure.** `bootstrapAdminUser()` and configured admin credentials need review against deployed env; production secrets are absent from Secrets Manager and SSM inventory. Ensure strong unique admin password, rotate JWT and external API credentials into Secrets Manager, remove any source/default values, use least-privilege IAM, and inspect CloudTrail/audit history for prior access. Never paste secret values into audit artifacts.

## High priority: before customer scale / next launch gate

- **No reliable production backup implementation in repo.** `backup-db.sh` dumps a Docker-local `billket-postgres`, not AWS RDS; it is not wired to App Runner and uses `docker exec -t` in a pipeline. Admin backup code copies `prisma/dev.db` even when production uses PostgreSQL. Replace with managed RDS snapshots/PITR plus encrypted off-account copies, monitor backup age/failure, document RPO/RTO, and perform quarterly restore drills.
- **No HA or capacity margin.** `db.t4g.micro`, 20 GB gp2, single AZ, no read replicas, no Performance Insights, and no CloudWatch alarms are configured/visible. Establish load tests and SLOs; monitor CPU, memory, connections, storage, latency, errors, queue age, and backup status. Use RDS Proxy/pooling or a bounded Prisma pool if concurrent instances grow. Scale after measurements.
- **Business records are not consistently transactional.** Invoice create nests line items (atomic within that Prisma call) but does not transactionally adjust stock, ledger, sequence/counters, or sync state. Concurrent invoice numbering/stock changes can race. Use database transactions, atomic counter/stock updates, unique constraints, idempotency keys, and invariant checks; make invoice posting an all-or-nothing operation.
- **Rate limiting is only process memory and only wired to admin login.** It resets on restart, is per instance, and trusts the leftmost `X-Forwarded-For` string. Standard auth register/login and sync mutations have no general distributed throttling. Add a managed distributed limiter (Redis only if needed; API Gateway/WAF may be simpler), configure trusted proxies, and bound request size/rate for uploads and expensive compliance routes.
- **CORS is open with credentials.** Fastify registers `origin: true, credentials: true`; use explicit trusted web origins and disable credentials for untrusted origins.
- **No response/request size and pagination controls on many list routes.** E.g. invoices, customers, products, ledger are unbounded. Add validated pagination, limits, indexes for tenant/time filters, and avoid returning full invoice histories in admin paths.
- **Sensitive tax credentials appear stored as plaintext.** `Business.nicPassword` is written/read directly and NIC session token is persisted. Encrypt at application layer with KMS-managed key, redact from API/log/admin responses, rotate credentials, and apply least privilege. Verify any client-side backup encryption separately.
- **90-day bearer JWTs amplify token theft risk.** No refresh-token rotation/revocation model is evident. Shorten access-token lifetime and add revocable rotating refresh sessions/device controls.
- **Play Store reviewer account is auto-provisioned on every backend startup.** `seedPlayStoreTestAccount()` creates/updates a fixed reviewer business and forces Pro status. Make this explicit, isolated to a separate environment, and never run against production customer DB.

## Medium / plan after critical controls

- The backend uses Prisma `db push` rather than checked-in migrations; schema provider is rewritten in place by `prepare-db.js`. Split SQLite and PostgreSQL schemas/config cleanly, commit migration history, pin runtime/build inputs, and make CI fail on schema drift.
- Kafka and Redis are not present in this app or account inventory. The current sync queue is a PostgreSQL table and synchronously attempts materialization in the request. Do not add Kafka by default; first make the durable DB outbox asynchronous with bounded workers, leases/locking, retry backoff, DLQ/poison-item handling, idempotent consumers, and queue-age monitoring. Consider SQS for decoupling before Kafka unless replay/throughput/streaming requirements justify Kafka. Redis is useful for distributed rate limits/cache/coordination only after measured need.
- Sync delta uses `createdAt` as a cursor while records can be updated later; updates may not be returned. Pagination and equal timestamps can also skip/duplicate changes. Add monotonic change sequence or updated-at plus stable ID cursor, tombstones, and per-entity conflict rules.
- Numerous `catch {}` blocks suppress migration, backup audit, and sync errors. Replace with structured logs/metrics and explicit error paths.
- Invoice totals are computed server-side, but schema accepts broad numeric values without bounds/precision checks. Validate finite nonnegative amounts, dates, GST rates, item counts, and ownership of referenced customer/product IDs.
- Domain-level tests are extensive but production operations are not tested by the repo scripts. Add integration tests against PostgreSQL, migration compatibility tests, concurrency/idempotency tests, auth isolation tests, backup/restore drills, dependency/SAST/secrets scanning, and staged deployment gates. Do not treat the existing SQLite test suite as PostgreSQL operational proof.

## Platform research / recommended pattern

BillBook's private production architecture is not verifiable from this repository or AWS inventory; do not claim its internal implementation. Public production-grade patterns applicable here are: explicit versioned expand/contract migrations; managed relational DB with private networking, PITR, deletion protection and tested restores; immutable encrypted off-host backups; durable outbox/queue with idempotent consumers; tenant-scoped authorization at every data boundary; bounded APIs and distributed rate controls; short-lived/revocable credentials; staged rollouts and health/rollback gates. For this workload, RDS PostgreSQL + migration tooling + RDS PITR/S3 backup vault + a transactional outbox and optionally SQS is a reasonable baseline; Kafka is likely unnecessary until measured event-streaming/replay needs arise.

## AWS inventory evidence (read-only)

- Account identity: `301556367760`; IAM principal `dev-sinan`.
- `billket-db` (`ap-south-1`): PostgreSQL 18.3, `db.t4g.micro`, 20 GB gp2, available, encrypted with KMS, public flag true, Multi-AZ false, deletion protection false, retention 1 day, latest restorable time `2026-11-30T09:57:49Z`, max storage autoscaling 1 TB.
- Snapshot list returned three automated snapshots dated 27, 28, and 29 Nov 2026.
- RDS security group `sg-073ee3d20501815c3` is the default group: inbound all protocols only from itself; egress all IPv4. No public CIDR ingress was observed.
- No inventory resources found in scanned enabled regions for S3 buckets, ElastiCache, MSK, ECS clusters, Lambda functions, App Runner services, Secrets Manager secrets, SSM parameters, or CloudWatch alarms. App Runner regional endpoint calls errored in several unsupported regions; region coverage is therefore incomplete for App Runner.

## Important limitations / immediate verification needed

- This audit did not connect to or query the production database, view secret values, inspect AWS IAM policies/CloudTrail, or exercise public endpoints. The GitHub repo was fetched as current public `main`; its commit is the local HEAD. AWS scan covered services named above across opt-in enabled regions, with App Runner endpoint limitations.
- Confirm where the running API is hosted and which `DATABASE_URL` it actually receives. The RDS security group shown permits only same-group ingress, which does not by itself show how the application connects.
- Before touching production: take a manual RDS snapshot, preserve migration/schema state, record row counts and checksums on a restored copy, and stop release automation from running Prisma schema push.

## Suggested order

1. Freeze automatic production schema push; make a verified manual snapshot and restore test.
2. Fix sync explicit-tenant resolution and disable/impose a recovery window on remote deletes.
3. Harden RDS networking, backups/PITR, deletion protection, secrets, and monitoring.
4. Replace local-file backups and SQLite admin backup with immutable managed backups.
5. Add reviewed migrations, transactionally correct invoice/stock/ledger posting, and PostgreSQL integration/concurrency coverage.
6. Apply API hardening (CORS, request limits, pagination, rate limiting, token lifecycle), then capacity/load testing and any queue infrastructure.

No AWS resources were modified during this audit.
