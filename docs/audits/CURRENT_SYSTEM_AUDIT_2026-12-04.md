# Billket current-state production and website readiness audit

**Audit date:** 4 December 2026 (Asia/Kolkata)  
**Verdict:** **Not ready for a production customer website or a claim of end-to-end Flutter readiness.** The live API is reachable over plain HTTP, HTTPS port 443 refuses connections, CORS reflects an arbitrary website origin while allowing credentials, and the mobile app's default API IP does not reach the supplied server. The current production database target and AWS controls could not be re-verified in this session because the AWS connection requires reauthentication.

## Executive findings

1. **Live traffic is not protected by TLS.** `http://13.234.99.66/health` returned 200 from Nginx on 3 Dec 2026 at 19:18 UTC; connecting to `https://13.234.99.66/health` on port 443 was refused. The Android app explicitly permits cleartext traffic and defaults to a different, timed-out IP. Login credentials, bearer tokens, accounting data, and API responses are therefore at risk of interception or modification on an untrusted network.
2. **The live and checked-in backends differ.** Public `main` at commit `1bac6d730a9d196d4cea872dedb7a1e723d71ba6` returns `service: billket-backend`; the live health route returned `service: pricepilot-bill-backend`. The deployed admin HTML also differs from the repository. I could not inspect the EC2 source tree or map the running process to a Git commit.
3. **The existing website is not a separate customer website.** The repository contains a Flutter Web scaffold for the business app and a static `/admin/` executive console. The admin console is live. The Flutter Web build succeeds, but its database is configured in memory on Web, and its API domain/TLS configuration is not production-ready. No customer-facing standalone website was identified.
4. **Data protection remains unresolved.** Source code still runs Prisma `db push` at backend startup and continues even when that schema push fails. The repository has no checked-in Prisma migration directory. This does not prove that a destructive schema change has happened, but it is not a safe production migration process.
5. **The app did not pass all checks.** Flutter analysis reports a duplicate map key; 12 Flutter tests failed, with PDF tests including hard-coded fixture paths from another machine; Android debug APK build is blocked by a missing signing-properties file; and one backend test fails when Razorpay test credentials are not configured.
6. **AWS/database state is not current-verified.** The AWS plugin returned “requires reauthentication.” No AWS CLI or default SSH key directory was present locally. I did not query or modify PostgreSQL. Earlier AWS observations dated 30 Nov are cited only as historical context, not current state.

## Repository and branch verification

- Repository: [soumya031/Bill-App](https://github.com/soumya031/Bill-App), branch `main`.
- Latest remote `main` fetched at `1bac6d730a9d196d4cea872dedb7a1e723d71ba6` (commit date 30 Nov 2026). The local `main` and `codex/production-readiness-audit` branch pointers now both equal this remote commit.
- The active branch is `codex/production-readiness-audit`, in line with the separate-branch requirement. The repository has no configured Git remote, so the fetch was done directly from the supplied HTTPS repository URL.
- Tracked application files have no pending edits after the checks. Two earlier untracked reports remain in the checkout: `AUDIT_REPORT.md` and `FINAL_PRODUCTION_READINESS_REPORT.md`. The report from this audit is a separate file.
- The repository tracks 3,087 files beneath `backend/node_modules` despite `.gitignore` rules. This bloats and destabilizes installs and can make committed dependency contents diverge from the lockfile. Remove those files from version control in a reviewed cleanup change; do not delete local project data as part of that cleanup.

## Existing architecture and website inventory

- **Flutter app:** `app/` contains Android-first business workflows, local SQLite repositories, offline sync, reporting, and platform/web scaffolding.
- **Backend:** Fastify + TypeScript, Prisma data access, JWT auth, PostgreSQL production build path, sync endpoints, subscription/compliance integrations, and a static admin console under `backend/public/admin/`.
- **Database/schema:** `backend/prisma/schema.prisma` declares SQLite for local development. Docker/App Runner build steps rewrite it to PostgreSQL. `backend/docker-entrypoint.sh` applies `prisma db push` automatically unless explicitly skipped. There is no `backend/prisma/migrations/` history.
- **Documentation mismatch:** `backend/README.md` still describes in-memory persistence and a future move to PostgreSQL/Prisma, while the current server source uses Prisma. Deployment docs also include both a Docker-local PostgreSQL path and a PostgreSQL cloud path. They do not establish which target the live service is using.
- **Customer web UI:** `app/web/` is Flutter's bootstrap/PWA shell; the product UI is implemented in shared Flutter code. It is not a separately designed customer web portal. `AppDatabase._connectWeb()` opens an in-memory database, so unsynced changes do not have durable browser storage across reloads. This must be addressed before using the web client for business data.
- **Admin web UI:** `/admin/` returns 200 and serves the executive admin application. Its production HTML uses `admin@pricepilot.in` as a placeholder while repository HTML uses `admin@billket.example`; production CSS has an extra `.auth-quick-dev` rule. The downloaded admin JavaScript matched the local file. These differences may be intentional edits, but they confirm artifact drift.

## Live EC2/API checks (read-only)

Checked only public GET requests and one CORS response; no login, registration, writes, backup, or delete request was sent.

| Check | Observation |
|---|---|
| `http://13.234.99.66/health` | HTTP 200, Nginx 1.28.3 (Ubuntu); backend reports `pricepilot-bill-backend`. |
| `https://13.234.99.66/health` | TCP port 443 connection refused. |
| `http://43.204.237.49/health` | Timed out; this is the API client's checked-in default URL. |
| `GET /api/v1/subscription/plans` | HTTP 200. |
| `GET /api/v1/businesses` without auth | HTTP 401, bearer token required. This only checks the unauthenticated gate. |
| `GET /admin/` | HTTP 200, admin console served. |
| CORS probe with `Origin: https://untrusted.example` | Response reflected that origin and returned `access-control-allow-credentials: true`. |

The CORS result is an unsafe allowlist posture. Restrict browser origins to owned HTTPS domains and test credential behavior. The presence of `X-Frame-Options`, `X-Content-Type-Options`, and other headers does not compensate for cleartext transport or broad CORS.

## Highest-priority risks

### P0 - resolve before customer production use

1. **Add HTTPS at the real production API hostname.** Configure a certificate and port 443, redirect or reject port 80, then enable HSTS. Do not use the raw IP as a production origin. Configure the Flutter release build to use the real HTTPS API origin via `API_BASE_URL`; remove Android cleartext permission for release builds. The needed domain was not supplied.
2. **Restrict CORS.** Replace reflected `origin: true` with an explicit allowlist of production and staging web origins. Do not rely on CORS as authentication.
3. **Stop runtime schema pushes.** Disable `prisma db push` at production startup; use reviewed, versioned migrations and fail the rollout on migration error. Before a schema change, identify the actual database target, take a recoverable snapshot, and test migration and restore against a staging clone. Do not run schema changes against the live database until AWS access is restored and the recovery point is verified.
4. **Reconcile live release and database target.** Confirm whether EC2 connects to the Docker-local PostgreSQL container, the RDS instance noted in the earlier audit, or another endpoint. Record the deployed commit/image digest and environment variable names without exposing their values. No database or server filesystem inspection was possible this turn.
5. **Prevent web data loss.** Replace the Flutter Web in-memory SQLite database with durable browser storage and tested sync recovery, or design the web client as explicitly online-only with atomic server-backed operations and no locally acknowledged unsynced writes.

### P1 - next staged release

6. **Make local commit and sync enqueue atomic.** `finalizeSale` commits invoice/items/stock/ledger/initial payment to SQLite, then enqueues sync afterward. A crash in between leaves durable financial data with no pending sync event. Use a transactional local outbox. On the server, invoice item replacement catches write errors, which can let a queue item appear successful with incomplete rows; make invoice and all children one transaction and propagate failures.
7. **Repair endpoint configuration and test auth/sync safely.** The source has a build-time `API_BASE_URL` setting but its default is `http://43.204.237.49`, while the supplied live IP is `13.234.99.66`. Do not ship a build using either plain-HTTP URL. After TLS exists, test against staging with dedicated test accounts, not live customer registration.
8. **Use stable IDs and idempotency.** Client idempotency keys include the current timestamp, so retries can become new events. Use an immutable key per logical operation and globally unique offline entity identifiers; add multi-device collision and replay tests.
9. **Complete cloud recovery controls.** Verify actual RDS/EC2 backup configuration, establish a defined RPO/RTO, use durable encrypted off-host backups, add retention and alerts, and perform a restore drill. Local backup-file routes and a SQLite admin backup do not prove PostgreSQL recovery.
10. **Close the security/dependency gaps.** `npm audit --omit=dev` found six advisories (four moderate, two high), including high findings in `zod` and `follow-redirects`. Review the lockfile and update safely with regression tests; do not blindly apply major-version fixes. The repository also has a committed Docker fallback database password; confirm it is not used anywhere and rotate it if it was.

### P2 - reliability and scale

11. Replace process-memory OTP/rate-limit state with shared rate controls where multi-instance behavior is required; remove fixed test-phone OTP bypasses from production.
12. Add bounded cursor pagination and indexes based on observed query plans. Current business list endpoints are unbounded and the Prisma schema has no explicit `@@index` declarations beyond uniqueness constraints.
13. Replace created-at-only sync cursors with stable ordered change cursors/tombstones, bounded asynchronous workers, retry/backoff, dead-letter handling, and queue-age alerting.
14. Add structured redacted production logs, request correlation IDs, CloudWatch (or equivalent) forwarding, and alerts for auth abuse, failed sync, DB/storage pressure, and backup failures.
15. Keep JWT access sessions revocable/short-lived, encrypt NIC secrets at rest with managed key handling, and enforce tenant ownership on every sync/read/write path. A previous audit found explicit-tenant fallback and client-driven hard-delete risks; these remain to be checked/fixed against the deployed commit.

## Build and verification results

### Flutter

- `flutter doctor -v`: no environment issues; Flutter 3.47.9, Dart 3.13.7, Android SDK 36, JDK 21, Android emulator available.
- `flutter analyze`: failed with a duplicate key warning at `app/lib/core/models.dart:949`; one additional `prefer_const_constructors` info in `gst_center_screen.dart`.
- `flutter test`: 317 passed, 12 failed. PDF tests include `PathNotFoundException` for a fixture hard-coded to `/home/kira/.gemini/antigravity/brain/.../scratch/our_tally_sample.pdf`, which is absent from this checkout. The suite is not portable/reproducible as checked in.
- `flutter build web --release --dart-define=API_BASE_URL=https://api.billket.example`: succeeded and generated `app/build/web/`. The hostname was a compile-only placeholder, not a live integration test. The build emitted WebAssembly compatibility warnings for `dart:ffi` in `printing`/`ffi`, image-package lint warnings, and a missing Cupertino icon font warning; the regular JavaScript Web build completed.
- `flutter build apk --debug`: failed during Gradle configuration because `app/android/key.properties` is absent and the Gradle script throws from the release-signing configuration. No debug APK/AAB was produced. No signing key or Android file was changed.

### Backend

- `npm run build`: passed after installing locked dependencies and generating Prisma Client, under local Node 26 (the Dockerfile specifies Node 20).
- Backend tests: ran all six test files with Node's test runner against a newly initialized local SQLite DB, not production PostgreSQL. 51/52 passed; the subscription create-order test failed because no Razorpay `key_id`/OAuth token was configured. No production credentials were used.
- The checked-in `npm test` script itself is not portable: `NODE_ENV=test` shell syntax fails in PowerShell, and the command invokes one script file while listing the other test files as arguments rather than using Node's test runner.
- `npm audit --omit=dev`: 6 total findings (4 moderate, 2 high); review and remediate in a separate dependency change.

## AWS/database verification limits

The AWS Core connection returned **“This app connection requires reauthentication.”** The AWS CLI is not installed locally and the default `~/.ssh` key directory is absent. I did not access `/home/ubuntu/Bill-App`, inspect EC2/Docker environment values, connect to PostgreSQL, read secrets, or modify AWS resources.

The prior 30 Nov audit reported an RDS PostgreSQL instance `billket-db` in `ap-south-1` with one-day backup retention, `MultiAZ=false`, `DeletionProtection=false`, and `PubliclyAccessible=true`; its attached default security group had self-referencing ingress rather than an open public CIDR. Treat those as **historical observations only** until the AWS connection is reauthenticated and the current resources are checked again. The previous audit is [AUDIT_REPORT.md](AUDIT_REPORT.md).

## Work completed and not completed

- Updated local `main` and the active `codex/production-readiness-audit` branch pointers to the fetched GitHub `main` commit. No application source was changed.
- Built the existing Flutter Web app locally as a compile check; it is not deployed and is not validated against a real HTTPS API.
- Confirmed the live admin console and API are reachable on the supplied IP over HTTP; no account or database writes were made.
- The customer-facing website is **not ready to release**. Required next inputs/access are AWS connection reauthentication and the approved HTTPS API/web domain. After those, inspect the live EC2 deployment and database configuration, complete P0 fixes on staging, verify the web persistence/sync model, and repeat the suite before any deployment approval.

**Production impact:** No AWS resources, production APIs, production accounts, or production database data were changed. Local generated test database files and temporary test outputs were removed; tracked dependency/build changes produced by verification were restored.
