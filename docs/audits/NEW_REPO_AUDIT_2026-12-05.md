# Billket new repository audit — 2026-12-05

## Scope and verdict

Reviewed the public repository `https://github.com/Billkett/Billket`, default branch `fix/multi-device-sync`, commit `d04ade1a738184d1f472f24f6c042e04901a3a9` (2026-12-03). The GitHub default branch was confirmed via `git ls-remote --symref`; `main` is a separate, materially different/older snapshot. Audit covered repository layout, docs, CI/deploy/release workflows, Flutter data-layer/API/signing settings, backend auth/sync/backup/database configuration, secret tracking, and dependency audit. This was a static and local validation audit; no AWS production resources, DB contents, credentials, or deployments were changed.

**Verdict: NO-GO for production deployment or declaring the system fully ready.** Flutter source tests pass, but production identity/security, cleartext transport, schema handling, and deploy/rollback checks need correction and AWS state needs verification. The report is not a substitute for live AWS access or a restore rehearsal against current production backups.

## Highest-priority findings

### P0 — Production permits a public reviewer/demo owner account

`backend/src/services/twoFactorService.ts` exposes reviewer phone `9999999999` and OTPs `123456`, `1234`, `000000`, and `0000` without an environment guard. The endpoint returns a deterministic fast-path session for this phone, and `backend/src/services/playstore_seed.ts` runs at server startup. The seed creates a privileged, Pro-tier demo business and fills it with sample customer, invoice, product and bank records; it also updates the matching business metadata and subscription every boot. This creates a publicly discoverable account with owner access to its demo data and bypasses SMS. Do not put this on a production service. Gate behind an explicit isolated review environment and prevent seed execution in production; invalidate/remove the existing demo account only after the owner confirms its state and a safe one-time remediation plan. This finding is consistent with the committed `GOOGLE_PLAY_APP_ACCESS_CREDENTIALS.md`, which publishes the test phone and access code.

### P0 — API and Android permit cleartext HTTP

`app/lib/core/api_client.dart` defaults to `http://13.234.99.66`. Android network security configuration permits cleartext globally (`base-config cleartextTrafficPermitted="true"`) and specifically for both EC2 IPs. `docs/ARCHITECTURE.md` and current commit confirm HTTPS is not configured pending a domain. JWTs, OTP requests, invoices, customer data, and backup payloads can be observed or modified on-path. Establish a domain and TLS, switch the default to HTTPS, remove broad cleartext permission, and migrate old saved URLs in a tested rollout.

### P1 — Database startup schema mutation is still possible

`backend/docker-entrypoint.sh` runs `npx prisma db push --skip-generate` at every startup unless `SKIP_DB_PUSH=true`; failures are logged and startup continues. Root `docker-compose.yml` sets the flag, but other deployment/start paths may omit it. The repo uses `db push` rather than checked-in versioned Prisma migrations; the README also documents `prisma db push`. That makes schema changes implicit and weakens the claim that updates cannot remove data. Prisma schema currently defaults to SQLite, while the Docker build rewrites it to PostgreSQL. Replace startup `db push` with reviewed, versioned additive migrations and fail the release if migration or verification fails. Never run schema push against live data without a confirmed backup/restore procedure.

### P1 — Deployment pipeline has ineffective health and rollback checks

`.github/workflows/deploy-server.yml` uses `curl http://localhost/health` and succeeds if any server responds, which can be the old Nginx/API process even if the new container is unhealthy. The Compose API has `build:` but no explicit image tag, while the workflow rollback manipulates `bill-app-api:latest`; that tag is not defined by the compose build configuration. Its default dispatch ref is `main`, not the GitHub default branch `fix/multi-device-sync`. It backs up the database before deployment, but a non-empty dump is not a restore test or off-site backup. Pin the intended ref, tag immutable release images, health-check the specific container and release version, and rehearse actual rollback and database restore.

### P1 — Admin/database backup endpoint is SQLite-only

`backend/src/services/admin.ts` implements `/api/v1/admin/backups` by copying `prisma/dev.db`; its telemetry also labels/counts a local SQLite file. Production Compose config is PostgreSQL, so this API does not back up the production Postgres database. The separate deployment workflow invokes `pg_dump`, which is the applicable backup path, but stores the dump at `/home/ubuntu/db-backups` on the same server. Verify automated off-site copy, retention, encryption and restores before making data durability claims.

### P1 — Local build metadata is inconsistent with release CI

CI pins Flutter 3.50.1 and Node 20. Local Flutter 3.47.9 analysis/tests passed, but local runtime does not match CI. CI runs required tests plus admin/subscription tests with `continue-on-error: true`, so failures in those suites do not block a release. Run all suites as blocking checks on pinned toolchain before production release.

## Other relevant findings

- CORS is configured with `origin: true` and credentials; arbitrary origins are reflected. Use an explicit allow-list for known web origins.
- Rate limits use process-local `Map`s. They reset on restart, are not shared across multiple workers/instances, and have no explicit expiry sweep for many unique keys. Keep a proxy/WAF edge limit; use shared Redis-backed limits if horizontal scale is introduced. This stack does not currently use Kafka, Redis, or a durable background queue; database sync is synchronous request work with a persistent `SyncQueueItem` history.
- Sync persistence has strong pieces: transaction wraps applying a sync item and marking it synced, per-business unique sync IDs, idempotency keys, status/error tracking, and subscription payment webhook event idempotency. Confirm concurrency/duplicate behavior against Postgres in CI; current local backend execution could not be completed.
- Public demo docs publish static OTP/PIN information and seeded personal-looking sample data. Remove production demo credentials and keep synthetic records clearly isolated.
- The root build guide is stale: it still calls the product PricePilot, uses an obsolete repository URL, and gives generic release signing advice. The Flutter web HTML is placeholder branding (“A new Flutter project” / “pricepilot_bill”); web build exists, but there is no dedicated production website workflow, hosting config or browser/API integration evidence. Treat website as not yet production-ready.
- A committed Java credential guidance document contains test-login instructions, not a detected private key, API secret or signing keystore. No credential-pattern match for actual AWS/GitHub/API private keys was found in tracked source. Real secret values were not printed.
- Backend package audit on 2026-12-05: 2 moderate transitive advisories (`glob`, `minimatch`), 0 high/critical; npm reports fixes available. No automatic dependency update was applied.
- Prisma model includes optional destructive account deletion that removes tenant records in one transaction. This is user-requested erasure behavior, but should require explicit reauthentication, clear consequence confirmation and verified export/recovery UX. This is not invoked by schema/code deployment.

## Existing customer data wiped on updates?

The report does **not** support a claim that every code/schema update wipes production data. The configured Postgres volume is named `postgres_data`, and local SQLite migrations in `app/lib/data/app_database.dart` add columns/tables instead of deleting the database. Compose sets `SKIP_DB_PUSH=true`. However, an alternate startup path may execute Prisma `db push`; schema changes are not represented as reviewed migrations; current production volume/instance configuration was not inspected due to AWS reauthentication; and no restore test was run in this audit. The risk is therefore not closed. Before updates, take an independently verified backup, test restoration to an isolated DB, and use additive migrations with schema diff review.

## Validation performed

| Check | Result |
|---|---|
| Repository/default branch | Confirmed `fix/multi-device-sync` at `d04ade1a738184d1f472f24f6c042e04901a3a9`; clean after audit commands; local audit branch created |
| Flutter analyze | Passed, zero errors/warnings; 7 informational lints, Flutter 3.47.9 |
| Flutter tests | Passed, 450 tests |
| Android AAB | Failed before build: `app/android/key.properties` and signing keystore are intentionally absent |
| Backend build/tests | Not validated: Prisma Client generation stalled in Windows environment; attempted direct build without a generated client fails with Prisma delegate parameters typed as `any`; tests fail to initialize Prisma. No production database was used. |
| npm audit | 0 high/critical, 2 moderate transitive advisories |
| AWS/EC2/Postgres/backup state | Not checked: AWS connector requires reauthentication |
| Production HTTPS/API response | Not freshly checked in this pass |
| Deploy or production writes | None |

## Remediation order

1. Disable public reviewer/demo OTP and production seed behavior; use an isolated review environment and rotate any impacted credentials/tokens.
2. Configure HTTPS domain/certificate; default app API to HTTPS and disallow general cleartext traffic.
3. Replace runtime `prisma db push` with versioned additive migrations; enforce preflight DB backup plus isolated restore test.
4. Correct deployment ref, image tagging, container-specific health checking and rollback; require approvals and verified backups.
5. Implement/test real PostgreSQL backups off-instance; restore periodically and document recovery objectives.
6. Restrict CORS; add edge/shared rate limits and expiry/metrics; assess Postgres indexes/query plans and load targets.
7. Pin CI toolchains consistently, make every release suite blocking, run backend tests against temporary PostgreSQL as well as SQLite.
8. Finish the Billket web app with branded UI, production HTTPS API config, browser authentication/session review, authorization checks, responsive/API integration tests and separate hosting/deploy workflow.
9. Remove stale/contradictory documentation, secret patterns and test credentials; update runbooks after the above fixes are independently verified.

## AWS follow-up required

The AWS Core connector returned `UNAUTHORIZED: This app connection requires reauthentication`. This audit therefore does not certify EC2 identity/configuration, security groups, EBS volumes/snapshots, backup buckets/lifecycle/encryption, IAM, CloudWatch alarms, database row counts, live API behavior or recovery. Reconnect AWS Core, then run read-only inventory and backup/restore verification; do not modify resources without the separate approved change plan.
