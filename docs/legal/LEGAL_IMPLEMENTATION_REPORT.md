# Legal implementation report (2026-12-10)

## Files

**Backend**
- New:
  - `src/services/accountDeletion.ts`
  - `src/services/legal.ts`
  - `prisma/manual-migrations/20261210_privacy_requests.{postgresql,sqlite}.sql`
  - `test/account-deletion.test.ts`
- Changed:
  - `prisma/schema.prisma`: `User.termsVersion` and `termsAcceptedAt`; models `PrivacyRequest` and `RetainedPaymentRecord`.
  - `src/server.ts`: routes, the daily purge, imports.
  - `src/services/auth.ts`: `authAt` claim at real sign-in; `deleteUserAccount` now delegates.
  - `src/services/sync.ts`: PIN hash erased when staff are removed.
  - `public/admin/index.html`, `public/admin/js/admin.js`: Privacy Requests view.
  - `package.json`, `.github/workflows/ci.yml`, `test/server.test.ts`.

**Web**
- New:
  - `src/features/legal/` (`legalConfig.ts`, `LegalLayout.tsx`, `PrivacyPage.tsx`, `TermsPage.tsx`, `AccountDeletionPage.tsx`, `legal.css`, `legal.test.tsx`)
  - `scripts/legal-pages.mjs`
  - `public/robots.txt`, `public/sitemap.xml`, `public/_redirects`
- Changed:
  - `src/App.tsx`: public routes.
  - `src/lib/api.ts`: deletion and legal calls; the token is now sent to signed-in auth routes.
  - `LandingPage.tsx`: footer links.
  - `Login.tsx` and `Login.css`: legal notice.
  - `SubscriptionPage.tsx`: Terms and Privacy line.
  - `SettingsPage.tsx` and `.css`: Privacy & account card.
  - `package.json`: build runs the pre-render.

**App**
- New:
  - `lib/core/legal_links.dart`
  - `lib/features/more/delete_account_flow.dart`
  - `test/core/account_deletion_api_test.dart`
- Changed:
  - `lib/core/api_client.dart`: `deletionPreview`, `deleteAccount(proof)`, `AccountDeletionException`; `instance` made non-final for tests.
  - `lib/core/auth_service.dart`: `googleIdTokenForConfirmation`.
  - `lib/core/session.dart`: server-first deletion that never wipes the phone after a failure.
  - `lib/features/more/more_screen.dart`: Legal & privacy group; new flow; removed the unsupported "Complies with Google…" badge.
  - `lib/features/auth/login_screen.dart`: legal notice.
  - `test/features/account_deletion_test.dart`: rewritten for the new rules.

**Docs**
- The six files in `docs/legal/`.

## Endpoints

| Method and path | Auth | Purpose |
|---|---|---|
| GET `/api/v1/auth/account/deletion-preview` | Owner | What will be deleted; `recentSignIn` |
| DELETE `/api/v1/auth/account` | Owner + `confirm:"DELETE"` + recent sign-in or proof | Delete (rate-limited) |
| GET `/api/v1/auth/legal` | Optional | Terms version status |
| POST `/api/v1/auth/legal/accept` | Owner | Record acceptance (409 while unpublished) |
| GET `/api/v1/admin/privacy-requests` | Admin | List (no PII) |
| POST `/api/v1/admin/privacy-requests/:id/retry` | Admin | Finish a failed, already-confirmed deletion |

## Database migration

`20261210_privacy_requests` is additive (two columns, two tables, indexes) and is now represented as `prisma/migrations/20261210000000_privacy_requests/migration.sql` for PostgreSQL deployments.
- Applied to the local SQLite `dev.db` and the test DB.
- **Not applied to production.**
- Do not run the older manual SQL separately after the Prisma migration. Verify migration history and a recoverable backup before any production migration.

## Test results (2026-12-10)

| Suite | Result |
|---|---|
| Backend, type check | Clean |
| Backend, all tests | **203 / 209 pass**. The 6 failures are Razorpay tests needing CI-only keys (same as before this work). The new `account-deletion.test.ts` passes 13/13 |
| Web, types and lint | Clean |
| Web, tests | **112 / 112 pass** (9 new) |
| Web, production build | OK. Pre-rendered `/privacy`, `/terms`, `/account-deletion` HTML |
| Browser check (Chrome, 390 px and 1280 px) | All 3 routes return 200 on direct load; correct title, canonical and `noindex`; no horizontal overflow (a phone table overflow was found and fixed); no page errors; footer links present |
| App, analyzer | No errors or warnings |
| App, tests | **583 / 583 pass** (6 new or rewritten deletion tests) |

**Not verified:**
- Real SMS OTP deletion end to end (needs a real phone).
- Google re-confirmation on a device.
- The new app screens on the emulator (it was stopped for low memory).
- Production deployment.
- Store submission.

## Known limitations

- Web Google sign-in is not configured, so Google-account users delete in the app or by email.
- There is no purge job for `PrivacyRequest` rows.
- There is no in-app re-acceptance prompt yet. The server reports `needsAcceptance`; add the prompt when the Terms are first published.
- Server logs are kept 30 days, shorter than the law suggests.
- Database backups don't exist yet.

## Deployment needs

1. Verify the 1.0.22 migration baseline against production history, then apply the Prisma migration through the reviewed deployment process.
2. Deploy the API.
3. Host the web build on billket.com with HTTPS.
4. Fill in the owner facts, get the lawyer review, then set `LEGAL_APPROVED`, `LEGAL_TERMS_VERSION` and the effective dates.
5. Release an app build.
6. Fill in the Play Console URLs and the Data safety form.

## Readiness verdict

**Technically implemented and tested; not legally ready to publish.** Deletion and the pages work end to end in tests and locally. Publishing is blocked by the owner facts and lawyer review, the domain hosting, the Play billing issue and log retention (see `LEGAL_COMPLIANCE_REPORT.md` §4).
