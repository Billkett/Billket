# Product claims & online reliability report (2026-12-10)

Nothing is committed or deployed. Prices, plan names, billing periods and every working entitlement are unchanged.

## 1. Product claim changes

| Claim (before) | Where | Now | Why |
|---|---|---|---|
| "Works offline on mobile" (hero) | `web/src/features/marketing/LandingPage.tsx` | "Phone and web, one account" | Online-only |
| "Keeps billing when the internet doesn't… works fully offline" (feature tile) | same | "Your books, kept in one place… Billket needs an internet connection" | Online-only |
| "Offline-first billing at the counter" | same | "Quick billing at the counter" | Online-only |
| FAQ "The Android app is offline-first…" | same | "No. Billket is an online service… you need a working internet connection" | Online-only |
| FAQ "Gold also adds Windows desktop support" | same | "There is no separate Windows app" | No Windows app |
| Gold "Windows & desktop support" | `marketingData.ts`, server `highlights`, app plan card | Removed (web: replaced by "Priority support", already a real Gold feature) | No Windows app |
| Gold "…on phone and Windows desktop" | app plan card description | "…on phone and web" | No Windows app |
| Business Pro "Customer loyalty & rewards" | `marketingData.ts`, server `highlights`, app card and description | Removed | Not built |
| Comparison row "Windows Desktop App: Gold+" | app comparison table | "Web app (browser): Silver+", which is what the server actually allows | Wrong platform and wrong tier |
| Comparison row "Customer Loyalty Club" | app comparison table | Removed | Not built |
| "Daily backup" / "Data Backup: Daily / Auto" | web, app, server highlights | "Cloud backups" / "Cloud backup files: Starter+" | No automatic backup runs; backups are made by the user |
| "Bills made offline appear after the phone syncs" | web Inventory note | Stock is worked out on the server from everything saved | Online-only |
| "Two phones selling … while offline" | web Reminders, app Home | "…at the same time" | Online-only |
| Reviewer notes: "Continue Offline" and "Offline First: ENABLED" | `GOOGLE_PLAY_APP_ACCESS_CREDENTIALS.md` | Internet required; the "No internet" screen | Sent to Google reviewers; the button no longer exists |
| "Works fully offline…" / "Offline first" / "Free: phone only" | `docs/ARCHITECTURE.md` | Online-only; every plan saves to the server | Accuracy |
| Admin panel subtitles about "offline synchronization" | `backend/public/admin/js/admin.js` | Neutral wording | Accuracy |

**Verified by:**
- new landing tests (the rendered page with every FAQ open has no offline, loyalty, Windows-app or automatic-backup claims, and says an internet connection is needed);
- a plan-data test (the 5 prices are unchanged, and no plan feature mentions those claims);
- a final repo search.

**Not changed:**
- Historical notes (`docs/WEB_*`, `SYNC_FIX_CHANGES.md`, `PROJECT_STATE*.md`). They record history, not current claims.
- `README.md`'s Windows build steps, which are a developer workflow.
- The Play Store listing text written for 1.0.22. It is on the `fix/multi-device-sync` branch, not here. **Check it for "offline" wording when merging.**

**Service promises to confirm:** "Priority support" (Gold) and "Dedicated relationship manager" (Business Pro) are promises a person must keep, not software. Keep them only if you can honour them.

## 2. Subscription plans

- **Business Pro:**
  - Everything in Gold with no limits; up to 10 businesses; unlimited staff; dedicated relationship manager.
  - Loyalty removed from what is sold.
  - The server's `customerLoyalty` setting is now `false`. Nothing in the app or web used it, so no one loses access to anything.
- **Gold:**
  - 10,000 customers and 25,000 items; unlimited e-way bills and restores; full accounting; 5 businesses and 5 staff; priority support.
  - Windows removed.
  - The server setting `windowsDesktop` is **kept unchanged**, because it is the switch that gives Silver and above web access. Changing it would have locked paying users out of the web.
- **Starter:** "daily backup" changed to "cloud backups" (manual backup files, Starter+). It matches what the server allows.
- **Existing subscribers:** nothing they can use was removed. Anyone who bought Business Pro because of the loyalty listing, or Gold because of the Windows listing, was promised something that never existed. **Owner decision:** whether to tell them and offer anything. A few may have bought on that basis.
- **Windows checkout simulation:** in `app/lib/core/razorpay_service.dart`, non-mobile builds simulate a payment. The server refuses unsigned payments (`verify-payment` checks the Razorpay signature; covered by the existing payment-hardening tests), so a simulated payment can never grant a plan. Nothing advertises the Windows app any more.

## 3. Online-only architecture

**What exists:**
- **The server is the source of truth for every plan.** `SYNC_TIERS` includes Free, so every plan saves to the server.
- **Web:** keeps no business data in storage; it reads and writes straight to the server.
- **App:** keeps a SQLite **working copy** for speed. A save writes it there, sends it at once and waits for the server (`confirmCloudSave`).
- **While the app can't reach Billket:** a full-screen "No internet" / "Can't reach Billket" screen blocks every screen, so nothing new can be entered.
- **Already removed in earlier work:** "Continue offline" on sign-in.
- **Older phones:** a migration for phones that still hold bills from before online-only is in place (server `CLOUD_MOVE_*`, app `repairUnsentRecords`). It uploads those bills; nothing is deleted.

**Changed now:**
- **Web:** a change is **never sent or kept** while the browser is offline. The request is refused at once with "You're not connected to the internet…".
- **App:** a save the server hasn't confirmed is no longer called "saved". It now says "not confirmed yet… don't enter it again".

**Not fully online-only yet (not rewritten here; doing so would be a large rewrite):**
1. **Records that were mid-upload when the connection dropped:** the app's outbox sends them again on reconnect. This is the *same* upload with the *same* key, so the server never applies it twice (see §5), but it happens automatically rather than after the user presses retry.
2. **The SQLite working copy:** it still holds full business data on the phone, and lists read from it. Fresh data is pulled on start and on every live update, and the app is blocked while offline.
3. **Unfinished bill drafts:** these are saved on the phone (`draft_invoice_<id>` in SharedPreferences) so a half-made bill survives the app being closed. They are never sent by themselves. **Owner decision:** keep them, or keep drafts in memory only.

A full move to direct server calls, with no local copy, would mean rewriting every app screen. That is out of scope, as the task said.

**What the web keeps in storage:**
- in sessionStorage: the session;
- in localStorage: preferences (plan cache, logo, lock settings, sync cursor).

## 4. Connectivity

| State | Web | App |
|---|---|---|
| Device has no network | Full screen: "You're not connected to the internet" (browser `offline` event or a failed request) | Full screen: "No internet connection" (Android reports no Wi-Fi or data) |
| Network, but Billket doesn't answer | "We're having trouble connecting to Billket" (request failed while the browser is online) | "Can't reach Billket… your internet may not be working, or Billket may be down" |
| Server error 502/503/504 | Same as "can't reach"; reads are retried twice first | Shown when the upload check fails |
| Too slow | Reads time out after 45 s, writes after 30 s, with the message "Billket took too long to answer" | Saves not confirmed within 10 s show "not confirmed yet" |
| Sign-in expired | 401 → token refresh → otherwise back to sign-in (unchanged) | Unchanged |

**Rules:**
- **No polling while things work.** Checks happen only on network events, failed requests, resuming the app or "Try again".
- **While down:** web checks `/health` at 5 s, 10 s, 20 s… up to 60 s. The app checks at 3, 3, 3, 6, 12, 24, then every 30 s (it used to be every 3–8 s for as long as it was down).
- **Typing is kept:** the web screen covers the page without closing it, so what was typed stays and is clearly marked "not saved". It is never stored for later.
- **When the connection is back,** the web reloads every list and figure from the server and the app pulls changes.
- **Public pages** (landing, privacy, terms, account deletion) are never blocked.

## 5. Transaction integrity

**What already prevents duplicate bills:**
- Every bill, payment, purchase, expense, product, party and stock change carries a fixed record ID (`syncUid`). Each table has a database rule allowing one record per ID per business, and the server saves by that ID.
- Stock and paid amounts are applied once, using flags (`stockApplied`, `invoicesApplied`) and before/after differences, inside one database transaction.
- Bill numbers are handed out by the server, with a database rule allowing each number once per business.

**Added now:**
- **The same key with the same details** (send-time stamps ignored) gets the **original result** back. Nothing is applied again.
- **The same key with different details** is refused with **409 `IDEMPOTENCY_KEY_REUSED`**, and the saved record is untouched.
- **Two identical requests at the same moment:** the second waits for the first (up to 8 s) and returns its result, instead of failing on the database's duplicate-key rule.
- **A change left "pending" or "failed"** is processed again only when the same request is sent again, which is an explicit retry.
- **New `GET /api/v1/sync/operation?businessId&key`** answers `saved` / `refused` / `in_progress` / `not_found` (plus the final bill number). Keys are scoped by business, and staff may use it too.
- **Web reconciliation:** when a save's answer is lost (network error, timeout, 5xx), it asks that endpoint after 1, 2 and 4 seconds:
  - saved → shown as saved;
  - `not_found` → "This has not been saved", and pressing Save again uses the same key, so it can't duplicate;
  - can't tell → "couldn't confirm… don't enter it again". It never reports a false failure.
- **Web keys fixed:**
  - Parties reused one key for every edit (now based on the content).
  - Backup restore reused a key across restores (now per restore).
  - A bill re-saved after an uncertain save no longer says its own number is "already used by another bill".
- **Old keys:** the server keeps every processed key (the existing `SyncQueueItem` log, which is also the sync history). **Not yet decided:** how long keys are kept; they currently grow with the change log.

## 6. Verification (commands actually run)

| Check | Result |
|---|---|
| `backend: npx tsc --noEmit` | Clean |
| `backend: node --test test/*.test.ts` | **213 / 219 pass**. The 6 failures are the Razorpay tests that need CI-only keys, unchanged. The new `transaction-integrity.test.ts` passes 9/9: concurrent identical bill (1 bill, stock once), lost-response retry, reused key with different details refused, status lookup, business isolation, concurrent payment counted once, explicit retry after a refusal |
| `web: tsc -b`, `oxlint` | Clean |
| `web: vitest run` | **126 / 126 pass**. New: online-only save tests (6), `contentKey`, connection screen (4), claim tests (2) |
| `web: vite build` + legal pre-render | OK |
| `app: flutter analyze` | No errors or warnings |
| `app: flutter test` | **584 / 584 pass**. Updated: "not confirmed" wording; "No internet" vs "Can't reach Billket" |

**Bug found by the new tests and fixed:** web reconciliation turned a definite "not saved" into "unconfirmed".

**Not verified:**
- Real phones with Wi-Fi on but no internet, and airplane mode.
- Concurrency on PostgreSQL. The tests run on SQLite, which runs requests one at a time; the duplicate-key handling is written for PostgreSQL's behaviour but not tested there.
- Live browser screenshots of the connection screen.
- Production deployment.

## 7. Deployment

- Deploy the API (new endpoint, key rules, `customerLoyalty` off, plan text). No database migration is needed.
- Deploy the web build.
- Release a new app build (wording, connection screen, plan text).
- Check the 1.0.22 Play listing text for offline claims when merging.
