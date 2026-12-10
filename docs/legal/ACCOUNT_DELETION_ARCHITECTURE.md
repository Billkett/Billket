# Account deletion architecture

## 1. Who can delete what

| Actor | Can delete | Cannot |
|---|---|---|
| Owner (a `User` who owns businesses) | Their account and **every business they own**, with all records | Any business they do not own |
| Staff (a `StaffAccount` signing in by phone and PIN) | Nothing on the server. They can sign out, which wipes their phone. Removal is done by the owner (the PIN hash is erased on removal) | The owner account (blocked by the staff route hook → 403, covered by a test) |
| Administrator | Only finishes a **failed** deletion the account holder already confirmed (`POST /api/v1/admin/privacy-requests/:id/retry`) | Starting a deletion for an arbitrary account |

There is one owner per business, so there is no co-owner whose records could be destroyed and no ownership-transfer flow. Staff records belong to the business, which controls them as the employer (Data Fiduciary). This is why staff self-deletion goes through the owner; the owner's next sync would recreate a staff account deleted on the server anyway (`sync.ts`).

## 2. Flow

1. Web `/account-deletion` (no prior session needed; sign-in with phone OTP inside the page) or app More → Danger zone → Delete Account & Data.
2. `GET /api/v1/auth/account/deletion-preview`: businesses, record counts, active plan, sign-in method, and whether the sign-in is recent.
3. The user ticks or types `DELETE`.
4. Identity: if the token's `authAt` (set only at real sign-in; **not** renewed by refresh) is within 15 minutes, no extra step. Otherwise a proof:
   - phone accounts: a fresh OTP (2Factor);
   - Google accounts: a fresh Google ID token whose email must match;
   - password accounts: the password.
5. `DELETE /api/v1/auth/account` with `{ confirm: 'DELETE', …proof }`. Rate limit: 5 wrong proofs per account per hour → 429.
6. The server runs one transaction (§3). On success → 200; the app then wipes the phone and the web clears the session.
7. On failure the transaction rolls back (nothing deleted). A `PrivacyRequest{status:'failed', userId}` is kept for retry, and the response says "Nothing was deleted".

Responses never reveal whether an arbitrary phone or email has an account. Deletion requires that account's own session, and OTP sending behaves the same for any number.

## 3. Transaction (`backend/src/services/accountDeletion.ts`)

1. Copy paid `SubscriptionOrder`s → `RetainedPaymentRecord`. Kept: order and payment ids, tier, amount, currency, dates. Buyer GSTIN, name and state are kept only if a GSTIN exists. `retainUntil` = FY end + 8 years.
2. `deleteMany` across `BUSINESS_SCOPED_MODELS`:
   - child rows first;
   - then documents, stock, money, sync, orders, units, parties, items, **StaffAccount, InvoiceSeries, DeviceSyncStatus**, and audit logs.
   - A test parses `schema.prisma` and fails if any model with `businessId` is missing from the list.
3. Delete `Business` rows, the actor's audit logs, and the `User`. This also ends every session, because tokens resolve the user on each request.
4. Earlier failed `PrivacyRequest`s for this user → completed, `userId` cleared. A new completed row stores only `subjectHash` (HMAC-SHA256 of the user id) and counts.
5. After commit: delete `backups/tenants/<businessId>` folders.

A repeat call finds no user and returns `alreadyDeleted`; with a stale token the auth hook already answers 401.

**Previous behaviour, now fixed:**
- Billket's own payment records were deleted.
- Staff, device and series rows were left behind.
- The deletion log kept nothing at all.
- The app swallowed server errors and wiped the phone anyway.

## 4. Retention exceptions

| Kept | Why | How long |
|---|---|---|
| `RetainedPaymentRecord` | Billket's own GST and accounting records | 8 years after the FY end (proposed; `PAYMENT_RECORD_RETENTION_YEARS`); purged daily |
| `PrivacyRequest` | Accountability | Proposed 3 years; purge job not built (owner to decide) |
| CloudWatch logs | Security | Expire on the log-group retention (currently 30 days) |

Customer businesses' own statutory records (CGST s.36) are **their** obligation; users are told to export first.

## 5. Subscriptions

Plans are one-off annual Razorpay orders with no mandate or auto-renew, so there is nothing to cancel at Razorpay and no future charge. Deletion ends the remaining plan time. Refunds follow the owner's refund policy (not yet decided); deletion does not trigger one. No real payments or refunds were made in tests.

## 6. Failure recovery

- Any error rolls back the whole transaction.
- A `failed` row is kept with `errorCode`.
- The user can retry. An admin can press "Finish deletion" in the admin panel (Privacy Requests), which reuses the same function.
- Backup-folder removal failures are logged and do not undo the database deletion.

## 7. Backups

The production database currently has **no automated backups** (see the readiness audit). When they are added:
- set backup retention (for example 35 days) and state it in the Privacy Policy;
- after any restore, re-apply deletions by replaying completed `PrivacyRequest`s. We cannot match by user id because only a hash is kept, so instead: before restoring, export the list of `subjectHash` values completed after the backup time; after restoring, delete every `User` whose `subjectHash(user.id)` is in that list, using `deleteAccount`;
- never restore a single account from a backup on request.

## 8. Security

- Server-side authorization only; the client never sends a user id.
- A fresh identity check, typed confirmation, and a rate limit.
- Staff blocked.
- No PII kept in logs or the deletion log.
- Reviewer fixed-OTP account: deletion only affects its own seeded businesses (it is re-seeded at start-up).
