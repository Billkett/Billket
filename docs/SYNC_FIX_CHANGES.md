# Multi-device sync fix — change log (2026-12-01 / 2026-12-02)

Branch: `fix/multi-device-sync`

## The problem

Edits made to a bill on one phone did not show up on another phone of the same business.

### Root cause

Every phone numbers its records with its own local SQLite autoincrement ids (1, 2, 3, …). The server stored synced rows under `businessId_localId`, so two phones' "invoice #2" were treated as the same record. This caused three kinds of damage:

* **Overwrites.** One phone's bill was overwritten by another phone's different bill.
* **Failed saves.** The second phone's bill failed to save with `Unique constraint failed on the fields: (id)`. Production had **24 such failed invoice changes**.
* **Same number on two phones.** Two phones could issue the same bill number (e.g. `INV-0012`) at the same time.

### Other problems in the same path

* **Pull never moved past old changes.** The pull cursor only looked at newly *created* rows, so edits to existing rows were never delivered.
* **Incoming changes overwrote data.** A partial change (e.g. a cancel) overwrote the total, customer and date with empty values.
* **Stock was overwritten.** Phones sent absolute stock values, so one phone's stock count overwrote the other's sales.
* **Deletes hit the wrong record.** A delete used the local id, which on the server could point at *another phone's* record.
* **Duplicates on replay.** Remote changes were applied with raw SQL, so payments, ledger entries and stock moves were duplicated or skipped.
* **One bad change blocked everything.** A single change that failed to apply stopped every later change.
* **The screen did not refresh.** After pulling remote data the UI kept showing old data until restart.

## The fix

### 1. Global sync id (`uid`)

* **New records** get a UUID on the phone.
* **Records that existed before the upgrade** get a stable `L-…` uid. The server matches these by their natural key (bill number, phone/name, SKU), so old data links up instead of duplicating.
* **Server storage:** a new `syncUid` column with a unique index `(businessId, syncUid)` on Customer, Supplier, Product, Invoice, Payment, Expense, StockMove, BankAccount and Cheque.
* **References** (customer, product, invoice, …) travel as uids, so they resolve to the right record on every phone.

### 2. Server (`backend/src/services/sync.ts`)

* **Upserts** match by uid. Only fields that were actually sent are updated, so partial changes no longer blank out data.
* **Same bill number on two phones:** the later bill is kept and renamed `INV-x-2`. A correction entry is appended to the change log so every phone, including the sender, gets the new number. The original log entries are never rewritten.
* **Deletes** only remove a record matched by uid. A delete that can't be matched safely is ignored, and the record stays.
* **Pull:**
  * reads the change log plus any table rows the log doesn't cover
  * uses a composite cursor and paging (`hasMore`)
  * removes duplicate entries within each page
* **Quota checks** are uid-aware, so an existing record is not counted as new.

### 3. App

* `app_database.dart` — additive migration:
  * a `uid` column and index on synced tables
  * a `sync_meta` table holding the legacy-id watermarks
  * a `sync_remote_failures` table
* `repositories.dart`:
  * **Outgoing changes** carry the full record snapshot, uid, reference uids and `originDevice`.
  * **Stock** travels as `_stockDelta`, a change amount rather than an absolute number.
  * **Incoming changes** run through the same functions the app uses itself:
    * `finalizeSale`, `updateSale`, `cancelInvoice`
    * `recordPayment`, `deletePayment`
    * `createPurchase`, `updatePurchase`, `deletePurchase`
    * `recordExpense`
    * …

    This keeps the ledger, stock and payments consistent. In this "remote apply" mode nothing is re-sent, renumbered or rejected for negative stock.
  * **Own changes** coming back from the server are skipped, unless the server adjusted them.
  * **Same bill number:** if this phone's bill is still unsynced, it is renamed and re-sent. If it has already synced, the incoming bill gets a temporary local number instead. Both cases are written to the `audit_log`.
  * **Failed incoming changes** are parked in `sync_remote_failures` and retried later (up to 25 attempts), so they never block the queue.
  * **Dates** in ISO format are converted to the app's `yyyy-MM-dd`.
* `sync_engine.dart` — retries parked changes, follows `hasMore` pages, and bumps `remoteDataVersion` after pulling.
* `app_shell.dart` — reloads the screens when `remoteDataVersion` changes.
* `sync_service.dart` — sends the uid as the entity id and reads `hasMore` from the pull response.

### 4. Tools

* `backend/prisma/manual-migrations/20261201_add_sync_uid.postgresql.sql` — additive, idempotent (`ADD COLUMN IF NOT EXISTS`, `CREATE UNIQUE INDEX IF NOT EXISTS`), runs in one transaction.
* `backend/scripts/repair-sync-failures.ts` — re-processes server changes stuck as `failed` using the new logic. It is a dry run unless `--apply` is given, and it never deletes anything.
  * **Skips stale changes (added 2026-12-02).** If a newer change for the same record (same uid, or the same bill number, party or product) has already synced, the old failed change is **not** replayed. It is labelled `superseded` and kept for audit. The first rehearsal showed that replaying it would move dates on INV-0012 and INV-0013 backwards.
  * **Redelivers recovered changes (added 2026-12-02).** Each recovered change is appended to the change log again with the current time. Phones' pull cursors are already past the original time, so without this the recovered bills would reach the server but never the other phones.
* Pull (`pullSyncChanges`) never serves `superseded` changes.

### 5. Test fixes (unrelated to sync, found during the full run)

* `app/test/utils/pdf_invoice_test.dart` — sample PDFs were written to a path on another developer's machine (`/home/kira/...`). They now go to the system temp folder.
* `app/test/features/signature_and_ui_fixes_test.dart` — the test still expected the old 1 s toast. Commit `14ae157` made the default 3.5 s, and the test now checks that.
* `backend/test/subscription.test.ts` — payment verification now double-checks each payment with Razorpay's servers (security hardening). The test now mocks that call, so tests never contact the real gateway. Production payment code was **not** changed.

### 6. Security, rate limiting and backup fixes (2026-12-02)

See `docs/GO_NO_GO_REPORT.md` for the findings.

* **Rate limits per client IP** (`backend/src/lib/rate_limiter.ts`, `server.ts`):
  * password login: 20 failures / 15 min
  * OTP SMS sends: 20 / hour
  * wrong OTPs: 20 / 15 min
  * registrations: 20 / hour

  Limits are generous on purpose because many mobile users share carrier IPs. When a limit is hit, the server returns `429` with a `Retry-After` header.
* **The client IP is no longer spoofable.** It is read from nginx's `X-Real-IP`, not from the client-controlled first `X-Forwarded-For` entry. This also fixes the admin-login lockout, which could previously be bypassed.
* **OTP brute force closed** (`twoFactorService.ts`):
  * an OTP is only checked against a request this server is still tracking
  * a different or stale `sessionId` is refused
  * the 5-attempt limit can no longer be bypassed after the session is dropped
* **Off-site backup option** (`backend/scripts/backup-db.sh`): set `BACKUP_S3_URI` to copy each verified backup to S3 with server-side encryption. The local copy is always kept, and an upload failure makes the job fail visibly.
* **Dependency patches:** `npm audit fix`, compatible versions only. Fastify 5.12.3 → 5.12.8 fixes a denial-of-service issue; follow-redirects, fast-uri and find-my-way were also patched.
* `backend/.envu` (an old copy of live secrets) is now owner-only (`600`) and git-ignored. Safety copies (`*.pre-*`, `credential-config-backup-*/`, …) are git-ignored too. Nothing was deleted.
* **New tests:** `backend/test/security-hardening.test.ts` (8 tests). `npm test` now also runs the payment-hardening, sync-multidevice and security suites.

### 7. Follow-up fixes (2026-12-02, second pass)

* **zod 3 → 4.6.7** (backend), fixing the high-severity memory-exhaustion advisory.
* **Backup retention:** `backup-db.sh` now keeps local backups 365 days instead of 14.
* **`backend/node_modules`** is no longer tracked by git. Files stay on disk.
* **HTTPS prep:**
  * `setup-nginx-ssl.sh` no longer forces an HTTP→HTTPS redirect unless `FORCE_HTTPS_REDIRECT=1`, so old app versions keep syncing.
  * `ApiClient.upgradeSavedBaseUrl` moves phones off the old built-in `http://43.204.237.49` once a build ships with an HTTPS default. It is applied when the saved address is loaded, and tested in `app/test/core/api_base_url_upgrade_test.dart`.

## Data safety

* **No delete or destructive statement was added.** Migrations only add columns, indexes and tables.
* **Production backup taken before the work:** `/home/ubuntu/db-backups/pre-sync-fix-20261201T181539Z.dump`
* **Rehearsal on a throwaway restore of that backup:**
  * the migration applied cleanly, and applying it again was harmless
  * row counts were unchanged (91 invoices, 47 customers)
  * the final repair run (2026-12-02):
    * recovered **4** changes, which together form INV-0021 and INV-0022, two bills that had never reached the server
    * skipped **20** stale changes (INV-0012, INV-0013) because newer data already existed
    * left **0** still failing
  * **every original row in all 30 tables is byte-for-byte identical** to the backup
  * the only additions are 2 bills, 3 bill lines, and sync-log status labels and redelivery entries
  * a phone that had already synced past 1 Dec receives INV-0021 and INV-0022, and no stale change is ever served
* **Phone 999999999** keeps its full permissions; nothing in this change touches roles.

## Test results (2026-12-02; backend re-run after the security and dependency changes)

| Suite | Result |
|---|---|
| Backend `sync-multidevice` (new) | 10/10 |
| Backend `server` | 17/17 |
| Backend `admin` | 14/14 |
| Backend `subscription` | 11/11 |
| Backend `sandbox` / `playstore` / `payment-hardening` | 5/5, 2/2, 11/11 |
| Backend `security-hardening` (new) | 8/8 |
| App, full `flutter test` (includes 11 new multi-device tests) | 337/337 |
| `tsc --noEmit`, `flutter analyze` | no errors or warnings |
| Docker build of the backend | OK |

## Deployment order (not done yet; needs approval)

1. Take a fresh backup:
   `docker exec billket-postgres pg_dump -U <user> -Fc <db> > /home/ubuntu/db-backups/pre-deploy-$(date -u +%Y%m%dT%H%M%SZ).dump`
2. Apply `20261201_add_sync_uid.postgresql.sql` to production.
3. Rebuild and restart the API: `docker compose build api && docker compose up -d api`. **The server must go live before the new app is released.**
4. Run the repair script from the `builder` image, dry run first and then `--apply`.
5. Release the new app build.

## Known limits

* **Old app versions** keep their old behaviour until they update: absolute stock, local-id deletes. Their deletes are ignored by the server rather than risk removing the wrong record.
* **Possible duplicates.** A customer or product created on two phones before this fix, with different names or phones, may appear twice. It can be merged by hand; nothing is deleted automatically.
* **Renumbered bills.** A bill issued with the same number on two phones keeps both copies; the later one is renamed `-2`.

## 8. App fixes in 1.0.16+32 (2026-12-02): subscription, POS, product expiry

No screen, feature or layout was changed. Only existing messages are reused.

* **Paid plan fell back to Free after every app restart.** This is the cause of the "buy subscription" popup for customers who had paid.
  * `SubscriptionService.init` read the business's plan with a column called `phone`, but the column is `business_phone`. The query failed on every phone, the error was swallowed, and the plan stayed Free.
  * Fixed in `lib/core/subscription_service.dart`.
  * Login (`login_screen.dart`) and startup hydration (`main.dart`) also dropped the plan's expiry date when copying the cloud business to the phone. Without that date, a paid plan counts as Free. Both now keep it.
  * After login, the app asks the server once which plan the business has (`main.dart`, the same call the Plans screen already makes). A plan bought on another phone therefore unlocks on every phone.
* **POS "not working".** Every POS entry point is unlocked by the Silver plan: the camera scanner, barcode-gun scanning in billing, and More → POS Hardware & Scanners. Because of the bug above, paying customers were treated as Free and got the upgrade popup instead. The scanner and thermal-print code itself checked out and is unchanged.
* **Product expiry.**
  * The near-expiry list and count (`repositories.dart`) used `expiry_date != ""`. In SQLite that is a column name, not an empty string, and newer SQLite builds reject it. It is now `''`.
  * **New: a 5-day warning when billing.** Adding a product that is expired or expires within 5 days (by tap, picker, camera or barcode gun) shows the existing orange warning message instead of "Added …" (`productExpiryWarning` in `invoice_builder_screen.dart`). The sale is never blocked.
* **New: daily reminder popup** (requested by the owner). When the dashboard opens, at most once a day per business, a "Reminders" popup lists:
  * products that expired or expire within 5 days
  * unpaid customer bills whose payment is due within 5 days or overdue (cancelled and fully paid bills are left out)

  It lives in `lib/core/due_alerts.dart` and uses `Repository.invoicesDueSoon`. It is an in-app popup, not a system notification, so no new plugin, permission or background service was added and nothing new needs Play review. Any error skips the reminder and can never crash the app. Purchases have no due date in the app, so supplier payments are not included.
* **The subscription query now reads the whole business row,** so it works on any database version.
* **Tests:** `test/features/expiry_and_subscription_fix_test.dart` (8 tests). The full app suite passes 351/351; `flutter analyze` reports 0 errors and 0 warnings.
* **Release build:** built on the server with `--android-skip-build-dependency-validation`. The server's Flutter asks for AGP 9.1.1; the project's 9.1.0 is unchanged. The AAB is signed with the upload key (SHA-256 `28:63:C1:54:…:86:5F`), passes `bundletool validate`, and its universal APK contains MainActivity and every plugin class after R8.
* **Version:** 1.0.16+32.

## 9. Release 1.0.17 (build 33), 2026-12-03

App-only changes; no server change or deploy needed. No data is deleted; the
only database change is two extra tables getting a sync `uid` column (additive).

**Sync**
- Returns, purchase orders, bank accounts, cheques (clear / bounce) and bank or
  cash transfers now sync between phones (`txn_return`, `txn_purchase_order`,
  `bank_account`, `cheque`, `txn_transfer`). These were the cause of To Collect /
  To Pay / bank balances differing between phones.
- A stock count typed in the product form is sent as an exact count
  (`_stockSet`), so phones whose stock drifted line up again.

**Stock limit**: a bill can never sell more than is in stock (5 in stock → 7 refused),
on every phone; only changes arriving from another phone are applied as-is.

**Plans**: each paid screen checks the plan itself (estimates, returns: Starter;
sales orders, purchase orders, challans, barcode / scanner: Silver), and unlocks
as soon as a plan is bought.

**Sign-out**: "Continue offline" is hidden after sign-out; demo cashier logins
only work inside the demo store.

**Numbers**: cancelled bills no longer count as sales or profit; sales returns
reverse their cost; named bank accounts are included in the bank balance; stock
value ignores negative stock and inactive items and uses purchase price when no
average cost exists; "This week / month / year" percentages compare with the same
number of days of the previous period.

**QR / verification**: payment QR codes are only drawn for a valid UPI ID; the
e-way bill check no longer invents a "verified" result when the portal can't be reached.

**Reminders**: editing an item's expiry date now saves (non-batch items kept the
old date); the reminder popup has a new design and re-appears when its content
changes; phone notifications (alarm sound) arrive at 9 AM while the app is closed,
also after a restart (flutter_local_notifications 22.3.3, inexact scheduling,
no exact-alarm permission).

**Updates**: Google Play in-app update check (in_app_update); a phone
notification and an "Update now" prompt when a newer version is published.

## 10. Release 1.0.18 (build 34), 2026-12-03

**Sync**: UPI ID now syncs (it was skipped as a local `_id` link); customer /
supplier deletes reach other phones; estimates, sales orders and delivery
challans (`txn_quotation` / `txn_sales_order` / `txn_challan`), bill design
(`txn_invoice_settings`) and the owner's app lock (`txn_app_lock`) sync.

**Plans**: every limit is enforced in the repository (bills and purchases per
calendar year, customers, suppliers, items, staff), so no screen or import can
pass it; a "limit reached" popup offers the upgrade. Free plan: 5 GST lookups
(server counts distinct GSTINs too). Free / Starter cannot use Billket on a
computer or browser (app screen + server `DESKTOP_PLAN_REQUIRED`). Near-expiry
reminders follow the Gold gate, payment reminders the Silver gate. Barcode
scans on plans without barcode are ignored silently (no popup).

**Security**: 3 wrong PIN / OTP / password tries lock for 30 minutes (phone and
server). Deleting the account or business data requires typing the business
name. Exempt: 999999999 and the Play reviewer number.

**Reminders**: alarm style. With "Alarms & reminders" allowed they ring exactly
at 9 AM (AndroidScheduleMode.alarmClock), repeat until opened or stopped
(FLAG_INSISTENT), have Open / Stop buttons and open a full-screen reminder page.

**Staff**: staff sign in on their own phone with mobile + PIN
(`POST /api/v1/auth/staff/login`; server table `StaffAccount`, PIN stored as a
bcrypt hash, additive migration `20261203_add_staff_account`). Staff tokens are
tied to one business, have their own version (owner sign-out does not affect
them; removing a staff member or changing their PIN / role does) and reach only
sync, their business, GST lookup and plan status. 19 permissions; default sets
per role, owner-customisable per staff member, plus custom roles with their
own name. Enforced in menus, quick actions, the repository and the server push
(owner-only data from a staff phone is accepted but not applied). Cashier edit
window now counts from when the bill was made (it used midnight). Staff added
before this release are re-sent once from the owner's phone.

Server changes (not yet deployed) need: `prisma/manual-migrations/20261203_add_staff_account.postgresql.sql`
applied, then the new image. Backups: `*.pre-staff-login-20261203`,
`*.pre-lockout-gst-desktop-20261203`, `*.pre-account-lock-20261203`,
`*.pre-desktop-silver-20261203`.
