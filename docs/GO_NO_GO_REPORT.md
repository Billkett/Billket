# Production go / no-go report — Billket multi-device sync and security release

**Date:** 2026-12-02  **Branch:** `fix/multi-device-sync` (not yet committed)  **Prepared for:** production deployment decision

## Decision: **GO**, with conditions

Deploy this release, following the runbook below exactly.

* **The server is fixed:** the sync data-loss bug and three security holes.
* **Customer data was protected in a full rehearsal on a copy of production.** Every original customer row in every table came out byte-for-byte identical.
* **No hard blockers remain for this release.**

Two serious problems were here before this release and are **not** fixed by it:
* plain-HTTP traffic
* backups kept only on the same server

This release does not make them worse. They should be scheduled right after (see "Must follow up").

| Conditions for GO | |
|---|---|
| 1 | Take a fresh backup immediately before deploying (runbook step 1) and confirm it says `BACKUP VERIFIED`. |
| 2 | Deploy the **server before** releasing the new app build. |
| 3 | Run the repair script as a **dry run first** and check it reports 4 to retry, 20 superseded. If the numbers differ a lot, stop and review. |
| 4 | Do not commit `backend/.envu`, `backend/node_modules/`, or the `*.pre-*` safety copies (now git-ignored). |

---

## Scorecard

| Area | Status | Evidence |
|---|---|---|
| Sync (multi-device) | ✅ GO | 10 server and 11 app two-phone tests; HTTP rehearsal on a production copy (12/12 checks) |
| Database / migration | ✅ GO | Additive only; idempotent; applied to a production copy; the schema then matches the code exactly (`prisma migrate diff`: empty) |
| Customer data safety | ✅ GO | All 30 tables compared to the backup: 0 original rows changed or lost |
| Repair of stuck bills | ✅ GO (after fix) | Recovers 4 changes (INV-0021, INV-0022), skips 20 stale ones, 0 failures; phones receive the recovered bills |
| Security — auth and rate limiting | ✅ GO (fixed today) | OTP brute-force hole closed; spoofable IP fixed; per-IP limits added; 8 new tests |
| Backup | ⚠️ GO with risk | Daily verified backups work (restore tested); but **on the same disk only** |
| Transport security (HTTPS) | ❌ Pre-existing risk | App uses `http://43.204.237.49`; no TLS. Not changed by this release |
| AWS (security group, IAM, snapshots) | ⚪ Not verified | Access to AWS metadata was not permitted; must be checked in the AWS console |
| Dependencies | ✅ | Fastify DoS and 3 other advisories patched; zod upgraded to 4. Remaining: 2 moderate (glob/minimatch, not reachable from user input) |
| Tests | ✅ | Backend 78/78 across 8 suites; app 340/340; `tsc` and `flutter analyze` clean; Docker image builds |

---

## What was verified, and how

### 1. Rehearsal on a copy of production (nothing touched production)
1. **Took a fresh backup.** Ran the production backup script, which only reads the database: `/home/ubuntu/backups/billket_db_20261202T054816Z.dump`, verified, SHA256 `3d8e1e24…`.
2. **Restored it** into a throwaway Postgres 16 container.
3. **Applied the migration**, twice, to prove it is idempotent.
4. **Compared the schema.** `prisma migrate diff` showed no difference, so the new code will not hit a missing column.
5. **Ran the new production Docker image** against the copy, with no payment or SMS keys so nothing external could be called. End-to-end over HTTP:
   * register a business
   * phone A and phone B push bills with the same local id and the same number (both kept, the second renamed `-2`)
   * B edits A's bill and A receives it
   * a partial cancel keeps the total and customer on the server
   * login lockout after 20 failures, and a forged `X-Forwarded-For` does not bypass it
   * another IP can still log in
   * a bad token is rejected
6. **Ran the repair script**, dry run and then apply: 4 recovered, 20 superseded, 0 failing.
7. **Compared every row of every table** with an untouched restore of the same backup:
   * 0 original rows changed or lost
   * added: 2 bills, 3 bill lines, and sync-log labels and redelivery entries
8. **Checked delivery to phones.** A phone whose cursor is already past 1 Dec receives INV-0021 and INV-0022, and the pull never serves a stale (superseded) change.
9. **Removed the throwaway containers.**

### 2. A data-loss bug caught by the rehearsal and fixed
The first rehearsal showed that blindly replaying the 24 stuck changes moved two existing bills' dates **backwards** (INV-0012: 28 Nov → 18 Nov; INV-0013: 30 Nov → 4 Nov). The changes were weeks old, and newer versions had synced since.

The repair now skips any failed change that a newer synced change replaced. It labels the change `superseded`, which is kept for audit and never deleted. It also re-sends recovered changes so phones actually receive them.

### 3. Security fixes made today
| Finding | Severity | Fix |
|---|---|---|
| **OTP brute force.** After 5 wrong tries (or expiry or restart) the server dropped its record of the OTP request. A caller could keep guessing using the `sessionId` that `/auth/phone/otp` returns, with no limit, enough to take over an account. | **High** | Only OTP requests the server is still tracking can be checked, a mismatched `sessionId` is refused, and the attempt limit can't be bypassed. A test proves the SMS gateway is called at most 5 times. |
| **Admin-login lockout bypass.** The IP was taken from the first `X-Forwarded-For` entry, which the client controls (nginx appends to it). | Medium | The IP now comes from nginx's `X-Real-IP` (`$remote_addr`, which cannot be forged). The API port is bound to 127.0.0.1, so only nginx can reach it. |
| **No rate limit** on password login, OTP SMS sending (each SMS costs credit), OTP verify or registration. | Medium | Per-IP limits of 20 per window. They are generous because many mobile users share one carrier IP. Replies are `429` with `Retry-After`; the app already shows the server's message. |
| `backend/.envu`: a readable-by-all, **not git-ignored** old secrets file. It still contains 4 **live** secrets: the Razorpay webhook secret, the admin password, the 2Factor API key and the Sandbox secret. | Medium | Now `chmod 600` and git-ignored. Never committed (checked git history). Not deleted. **Rotating those 4 secrets is recommended.** |
| Fastify denial-of-service advisory, plus three transitive advisories | Medium | Patched with compatible updates. |

Checked and OK:
* **Tenant isolation** on the backup routes: owner-only, with cross-business access denied.
* **Payment verification** checks the signature and re-checks the payment with Razorpay.
* **Login tokens** carry a `tokenVersion`, so logins are revoked when a user's role changes.
* **Ports:** only 22 and 80 are public; Postgres and the API listen on 127.0.0.1 only.
* **The old database password**, which was in git history, has been rotated.
* **Phone 999999999's full access is untouched,** as intended.
* **The Play Store review login** (9999999999) still works; covered by a test.

---

## Follow-ups: status as of 2026-12-02 (second pass)

| Priority | Item | Status | Still needed from the owner |
|---|---|---|---|
| **P0** | **HTTPS** | **Prepared.** `setup-nginx-ssl.sh` now keeps plain HTTP working by default (`--no-redirect`); forcing a redirect would break sync for phones on old app versions. The app now moves a saved old `http://43.204.237.49` address to the build's HTTPS address automatically, without touching addresses the user typed (3 tests). | **A domain name** pointed at 43.204.237.49, an email for Let's Encrypt, and **port 443 opened** in the AWS security group. Then: run the script, build the app with `--dart-define=API_BASE_URL=https://<domain>`, and later set `FORCE_HTTPS_REDIRECT=1` once old versions are gone. |
| **P0** | **Off-site backups** | **Prepared.** `backup-db.sh` uploads to S3 (SSE-AES256) when `BACKUP_S3_URI` is set. | An **S3 bucket** and an **IAM role on the EC2 instance** allowing `s3:PutObject` on it (or tell me and I'll set it up if the instance gets AWS access). Plus daily EBS snapshots (AWS Data Lifecycle Manager). |
| P1 | Rotate secrets | **Admin password:** can be rotated at deploy time; it is synced from `.env` when the server starts. | Regenerate the **Razorpay webhook secret**, **2Factor API key** and **Sandbox secret** in those dashboards and send them over (or paste them into `backend/.env` yourself). Afterwards `backend/.envu` holds only dead values and can be removed by you. |
| P1 | AWS review | Not possible from here: AWS access was blocked. | Console: SSH (22) only from your IP; 80 and 443 open; EBS encrypted; least-privilege IAM. The host firewall (ufw) is off, so the security group is the only network protection. |
| P2 | zod major upgrade | ✅ **Done:** zod 3 → 4.6.7; all 78 backend tests pass. | — |
| P2 | Backup retention | ✅ **Done:** local backups are kept 365 days instead of 14 (~150 KB each, ≈55 MB/year). | — |
| P2 | `node_modules` tracked in git | ✅ **Done:** removed from git tracking (`git rm --cached`; files stay on disk, the server is unaffected). | — |
| P3 | glob/minimatch advisories (moderate) | Accepted: no patched release exists in the range `@fastify/static` uses. They only scan the server's own static folder, never user input. | — |

**Re-verified after these changes:** backend 78/78 (8 suites), app 340/340, `flutter analyze` 0 errors/warnings, `tsc` clean, both Docker images build.

## Known behaviour after release (tell support staff)

* **Old app versions** keep their old sync behaviour until they update. Their deletes are ignored by the server rather than risk deleting the wrong record.
* **Duplicates from before the fix.** A customer or product created separately on two phones before the fix may appear twice. Merge them by hand; nothing is merged or deleted automatically.
* **Renumbered bills.** If two phones issued the same bill number, both bills are kept and the later one becomes `INV-xxxx-2`.
* **Shared IPs.** Very heavy use from one shared IP (20+ failed logins or OTP sends) is paused for 15–60 minutes.

---

## Deployment runbook

All commands run on the EC2 host from `/home/ubuntu/Bill-App`. Expected downtime is about 10–20 seconds while the API container restarts. Phones keep working offline and sync afterwards.

```bash
# 1. Fresh verified backup (must print BACKUP VERIFIED)
BACKUP_DIR=/home/ubuntu/backups backend/scripts/backup-db.sh

# 2. Keep the current image for rollback
docker tag bill-app-api bill-app-api:rollback-20261202

# 3. Additive schema change (safe to re-run)
docker exec -i billket-postgres psql -U billket_user -d billket_db -v ON_ERROR_STOP=1 \
  < backend/prisma/manual-migrations/20261201_add_sync_uid.postgresql.sql

# 4. Build and start the new API, then check health
docker compose build api && docker compose up -d api
sleep 15 && curl -s http://127.0.0.1:4000/health      # expect {"ok":true,...}

# 5. Repair stuck bills: DRY RUN first (expect: 4 would retry, superseded=20)
docker build --target builder -t billket-api-tools:sync-fix backend
docker run --rm --network bill-app_default --env-file backend/.env \
  billket-api-tools:sync-fix node --import tsx scripts/repair-sync-failures.ts
#    then apply (expect: fixed=4 still_failing=0)
docker run --rm --network bill-app_default --env-file backend/.env \
  billket-api-tools:sync-fix node --import tsx scripts/repair-sync-failures.ts --apply

# 6. Release the new app build (after the server is live)
```

**Rollback**:

```bash
docker tag bill-app-api:rollback-20261202 bill-app-api
docker compose up -d --no-build api
```

* **The schema change stays in place.** It only adds nullable columns, so the old code still works with it. No data restore is needed for a rollback.
* **Restore from the step-1 backup only if data is actually damaged:**
  ```bash
  pg_restore --clean -d billket_db <file>
  ```
  This **overwrites** current data. Decide carefully, and take another backup first.
