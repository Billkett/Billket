# Billket React Web — Product and Backend Map

**Prepared:** 2026-12-05  
**Repository:** `Billkett/Billket`  
**Reviewed ref:** `fix/multi-device-sync` at `d04ade1a738184d1f472f24f6c042e04901a3a9`  
**Purpose:** Phase 1 discovery deliverable for a React website using Billket’s existing API and PostgreSQL database.

## 1. Product boundary

The React site is a new client for the existing Billket product. The Fastify API and its PostgreSQL database remain the only cloud system of record. The site must not connect directly to Postgres, add a second cloud database, or create web-only copies of business records. The Flutter app’s on-device SQLite remains the mobile offline store; the website is online-first for its first release and reads/writes the same cloud businesses and records through the API.

The repository already includes a Flutter web target, but `app/web/index.html` is generated placeholder branding and there is no React application or dedicated website deployment workflow. This plan treats the React site as a separate frontend in this repository (suggested `web/` directory), reusing the backend and brand assets rather than treating the Flutter web target as the finished website.

### Existing platform behavior that determines scope

- The Flutter client sends `X-Client-Platform`; the server applies a desktop/web subscription gate. The current server blocks ordinary business-data APIs for Free and Starter businesses when the header is `web`, `windows`, `macos`, or `linux`. For the initial release, assume the existing Silver-or-higher web entitlement remains in effect. Changing this is a product and backend decision.
- The app is offline-first. The first React release should require a network connection and should show a clear connection/sync state. Browser offline writes and full local database parity are a later phase; do not imply that web works offline until implemented and tested.
- The database entities, money representation (integer paise), GST rules, invoice numbering, subscription quotas, and staff permissions must preserve the server/app rules. The web UI must not become a second authority for financial calculations.

## 2. Flutter navigation and workflow inventory

The mobile shell has five primary destinations: **Home**, **Parties**, **Items**, **Reports**, and **More**. It also exposes a prominent **Sale** action and a quick-action sheet.

### Quick actions and transaction workflows

- New sale / GST invoice
- Purchase bill
- Estimate / quotation
- Payment in and payment out
- Customer, supplier, and product creation
- Sales order and purchase order
- Delivery challan
- Credit note / sales return and debit note / purchase return
- Expense entry

### Main destinations

- **Home:** dashboard, receivables, payables, business activity, and operational alerts.
- **Parties:** customers and suppliers; party profiles and statements.
- **Items:** product catalogue, stock, product entry, restock/price/expiry review, barcode flows.
- **Reports:** period summaries, sales and stock reports, daybook, party statement, bill-wise profit, P&L, balance sheet, cash flow, GST summaries, and Tally export.
- **More:** subscription/plans; business switching and profile; all transactions; GST compliance; cash and bank; reports; import; audit trail; cloud backup/restore; data export; language; invoice settings; NIC e-invoice/e-way bill; POS hardware/scanners; app PIN, biometric and screen-capture settings; staff/roles; account deletion.

### Native/mobile behavior without a direct desktop equivalent

Biometric unlock, Android screen-capture blocking, local notifications/reminder alarms, Bluetooth/USB hardware scanners, local SQLite backup semantics, and fully offline operation are device-specific. Web alternatives can be evaluated separately (camera scanning, downloadable exports, browser notifications/PWA support), but should not be represented as parity until implemented.

## 3. Screen-to-API map

| Product area | Flutter behavior | Existing API surface | React web treatment / parity | Gap or condition |
|---|---|---|---|---|
| Sign in / register | Phone OTP, email/password, Google, onboarding | `POST /api/v1/auth/phone/otp`, `/phone/verify`, `/login`, `/register`, `/google`; `POST /api/v1/auth/refresh`; `POST /api/v1/auth/logout` | Reuse existing identity and bearer-token contract; web-specific login UI and session lifecycle | Google production login requires an ID token. The backend accepts `GOOGLE_CLIENT_ID`, Android, and iOS audiences; Flutter browser sign-in has a separate desktop/web client ID and a server client ID used for the verified ID token. React must request an audience accepted by the backend (the configured server/web client), or the backend audience allow-list must be extended for the chosen web client. Confirm Google authorized origins and audience before enabling this path. Current JWT lifetime is 90 days; browser storage and renewal need an explicit security design. |
| Staff sign in | Mobile + PIN; role-limited staff session | `POST /api/v1/auth/staff/login`; staff identity is also represented by `StaffAccount` and sync entities | Support after owner flows; present only staff-authorized routes/actions | Server staff guard allows sync push/pull, business read, subscription GET, verification, and auth routes; ordinary collection GET routes are denied to staff. Web staff data must use the sync API or backend authorization changes. |
| Business selection/profile | Business switcher, business setup/edit, GST profile | `GET/POST /api/v1/businesses`; `PATCH/PUT /api/v1/businesses/:id` | Business selector and editable profile; attach selected business to every request | Business writes have direct routes, but profile edits are not included in the server-row fallback table; route them through a logged sync operation or add a server change event so Flutter and other React sessions refresh. Selection must be verified against user ownership on server. |
| Dashboard | Local repository aggregates sales, cash, stock and alerts | Read APIs for businesses, customers, suppliers, products, invoices, payments, expenses, bank accounts, cheques and ledger | Use shared API data; initial dashboard may compute bounded summaries client-side | No business dashboard/report aggregate API. Collection routes generally fetch whole business datasets; pagination and server-side summaries are needed as volume grows. Do not copy Flutter financial formulas casually. |
| Customers / suppliers | List, search, profile, create/edit/delete, balances/statements | `GET/POST /api/v1/customers`; `GET/POST /api/v1/suppliers`; `/api/v1/sync/push` + `/sync/pull` for durable change history | Owner reads can use collection APIs; web edits/deletes should use the sync contract, while direct creates use the server-row fallback only when their domain effects are verified | Direct POST create routes write rows without a `SyncQueueItem`, but `pullSyncChanges` explicitly streams supported uncovered server rows (including rows created through web/API) to other clients. Use `/sync/push` for edits/deletes and prefer it for domain writes so idempotency, transactional business rules, and the canonical log are preserved. No dedicated edit/delete routes are exposed. |
| Products / inventory | Product list/form, stock and price, expiry, batches/serials, restock, barcode | `GET/POST /api/v1/products`; sync push/pull; GST lookup route can enrich business information | Owner reads via collection endpoint; synchronized upserts/deletes through sync; responsive table/detail/form | The pull path includes uncovered products, but `/sync/push` is the consistent write path for edits/deletes. Browser scanner is optional later. Confirm batch/serial/stock adjustments have safe sync entity support before exposing each operation. |
| Invoices / sales | Invoice builder/detail/list, GST, payment, print/share, numbering | `GET/POST /api/v1/invoices`; sync push/pull; customer/product reads; payment routes | Web invoice workspace and printable invoice; use server/app business rules and shared record IDs | Direct-created invoices are eligible for the server-row fallback in `pullSyncChanges`, but use `/sync/push` for invoice writes so quota checks, number adjustment, transaction effects, idempotency, and change history follow the mobile path. Verify tax, numbering, stock, ledger, and idempotency behavior. |
| Estimates / orders / challans / returns | Create/list/detail/convert sales documents | `GET/POST /api/v1/quotations`, `/orders`, `/purchase-orders`, `/challans`, `/returns`; sync push/pull | Build after core invoicing; match existing plan/role gates and lifecycle behavior | Uncovered server-created rows are included by the pull fallback for supported entities. Prefer `/sync/push` for all writes; conversion and delete semantics need cross-client tests. There are no dedicated REST update/delete routes. |
| Purchases / expenses | Purchase bill/order, supplier payable, expense forms | `GET/POST /api/v1/expenses`; `GET/POST /api/v1/purchase-orders`; sync routes; server sync handler maps purchase records to expense model | Read-only expense records appear in the Payments & expenses workspace; purchase writes remain deferred until the canonical purchase and accounting contract is available. | “Purchase” and “expense” share backend storage in some sync handling. The web read view therefore keeps those rows visible as expense records and must not duplicate legacy `Payment.type=expense` rows. |
| Payments / cash / bank | Payment in/out, bank accounts, cheques, transfers, ledger and cash hub | `GET/POST /api/v1/payments`, `/bank-accounts`, `/cheques`; `GET /api/v1/ledger`; sync routes | Payments & expenses and Cash & bank hub read the existing business-scoped records, summarize only safe values, mask account numbers, and refresh from sync. Financial writes and current balance totals remain deferred until ledger effects are canonical across clients. | Direct `POST /api/v1/payments`, `/expenses`, `/bank-accounts`, and `/cheques` do not reproduce all Flutter ledger/balance effects. No dedicated bank-transfer endpoint appears in the route inventory; transfers may be app-local/sync entities. |
| Reports / GST analytics | Many summaries derived from local SQLite; filters, export, statements | No general `/api/v1/reports/*` route. Inputs exist via collection APIs and `/ledger`; GST lookup `/api/v1/gst/lookup/:gstin`; GST/e-invoice/e-way bill routes exist | Start with basic sales/stock summaries if required; later add report APIs shared by mobile and web | Complex report calculations currently live in Flutter repositories. A second implementation can diverge. Prefer shared server report endpoints or a tested shared calculation package before accounting statements. Preserve role permissions for cost/profit/bank data. |
| GST compliance / NIC | GSTIN lookup, saved credentials, e-invoice, e-way bill | `GET/POST /api/v1/compliance/credentials`; `POST /einvoice/generate|cancel`; `POST /ewaybill/generate|cancel`; verification routes | Defer from first release until auth, secret handling, and browser-compatible workflows are validated | NIC credentials are highly sensitive; do not store them in browser local storage or return secrets to the client unnecessarily. External government-provider outages and credentials require explicit UX. |
| Subscriptions | Plans, entitlement/paywall, upgrades and payment verification | `GET /api/v1/subscription/plans`, `/quote`, `/status/:businessId`; `POST /create-order`, `/verify-payment`; webhook is server-to-server | Read entitlement from the same business; show existing plans and use the established provider flow | Do not mark a plan paid from browser state; payment confirmation remains server/webhook-authoritative. Existing server desktop gate controls access. |
| Staff / permissions | Staff management, role/feature access | Staff login route and sync push/pull; no dedicated staff-management REST resource routes | Implement after owner data workflows; permission-aware navigation/forms | Match the exact server permission map. Sync may return a skipped record for unauthorized staff writes; show that as rejected/skipped, not as success. |
| Backup / export / recycle bin | Cloud snapshot, restore, 12-hour recycle bin, export | `POST /api/v1/backup/upload`; `GET /list`, `/download/:id`; `DELETE /:id`; recycle operations flow through sync entities | Export/download can be web-friendly; backup/restore should be a later gated feature | The app prepares local backup payloads; the browser format/encryption compatibility needs specification. Existing admin DB-backup endpoint is SQLite-specific and is not a substitute for PostgreSQL production backup. |
| Admin operations | Separate admin portal | `/api/v1/admin/*` routes and existing `/admin/` static portal | Not part of the customer/business website MVP | Keep administrative control plane separate; do not expose admin routes in business navigation. |
| Account deletion | Destructive account/data deletion | `DELETE /api/v1/auth/account` | Defer or provide a carefully confirmed flow only after requirements are reviewed | It permanently deletes business records and backups; require reauthentication, consequence confirmation and clear recovery/export messaging. |

## 4. Authentication, authorization, and data contract

- Protected API requests require `Authorization: Bearer <JWT>`. The Flutter client also sends `X-Business-Id` and `X-Client-Platform`; the web client must send both consistently (`web` for the platform header).
- The backend reloads user role/token version for protected requests, scopes business resources by owner, and applies the desktop plan gate. Staff tokens receive additional route and entity-level permission checks.
- Auth endpoints include email/password, phone OTP, Google ID token, staff PIN, refresh and logout. Web Google login specifically needs a registered web audience accepted by server token verification.
- The mobile app persists its token through shared preferences (web storage under Flutter differs from React browser choices). React session persistence is an explicit design task; do not put credentials, JWTs or government API secrets in source code or localStorage by default. Review CSP/XSS protections and preferably add secure HttpOnly cookie support if the architecture can support same-site cookies; otherwise keep bearer tokens short-lived/in-memory or in session storage with strict CSP and documented trade-offs.
- Money fields use integer paise. IDs from mobile devices are not interchangeable with cloud IDs; sync records use global UIDs scoped to business. Web writes need the same identity/idempotency semantics.
- API responses are not a general typed public contract today. Add shared TypeScript schemas/types or generate a client from an OpenAPI contract before the React feature surface grows.

## 5. How React and Flutter stay connected

```mermaid
flowchart LR
  subgraph Flutter[Flutter client]
    FUI[Flutter UI] --> FDB[(Local SQLite + outbox)]
  end
  subgraph Web[React client]
    WUI[React UI] --> WAPI[Typed API client + query cache]
  end
  FDB -- "sync push / pull + cursor" --> API[Existing Fastify API]
  WAPI -- "REST reads + sync push / pull" --> API
  API --> RULES[Auth, tenant, plan and business rules]
  RULES --> DB[(One PostgreSQL database)]
  RULES --> LOG[(SyncQueueItem change history)]
  LOG -- "delta pull" --> FDB
  LOG -- "delta pull, then invalidate/refetch" --> WAPI
```

The existing architecture already has one PostgreSQL database and a bidirectional sync contract. Flutter saves offline changes in its on-device SQLite outbox, pushes them to the backend, and pulls changes made by other devices. React should use the same cloud API and sync contract; it should not create its own data store or protocol.

### Flutter path confirmed in source

1. Flutter sends authenticated requests with `Authorization: Bearer`, `X-Business-Id`, and `X-Client-Platform`; its platform is `web` when built for browser.
2. `SyncEngine` pushes queued records in batches of up to 50 to `POST /api/v1/sync/push`, with business ID, entity, global UID, operation, serialized payload and idempotency key. Failed batches retry item by item; retryable local failures are retained with backoff.
3. `enqueueSync` deduplicates by idempotency key. `processSyncItem` applies one item and marks it synced within a database transaction; quota-sensitive mutations also use the per-business quota lock.
4. Flutter pulls from `GET /api/v1/sync/pull` using an opaque composite cursor and page limit, applies changes through entity-specific reconciliation, parks failed payloads for retry, and persists the cursor per business. `hasMore` controls pagination. Mobile auto-sync runs on an interval (45 seconds by default) when the plan allows multi-device sync; local writes also trigger sync.

### Additional server-row fallback (important correction)

`pullSyncChanges` also reads supported business tables and synthesizes `_serverRow` upserts for rows that do not have a `syncUid` and are not already represented in the sync log. The source comment explicitly calls out records “created from the web dashboard or seed data.” Thus a direct collection `POST` does **not** automatically make a newly inserted supported row invisible to Flutter: the pull fallback can deliver it to phones. Once a row has a `syncUid` or a log entry, the table candidate is skipped and the change log is the delivery source. My earlier statement that all direct REST creates would be missed by Flutter was too broad and is corrected here.

### React integration pattern

- Use the same backend and database. Owners can use authenticated GET collection APIs for current server state; use `/sync/pull` with a per-user/per-business cursor to detect changes and invalidate/refetch affected views. Do not treat an in-memory query cache as durable data.
- Use `POST /sync/push` for creates, edits, deletes, conversions and other business mutations wherever the entity contract supports it. This reuses the mobile transaction, quota, UID, idempotency and event behavior. Direct POST collection routes are available and the pull fallback covers newly created supported rows, but these routes may have different business effects or lack sync idempotency; choose them only after entity-by-entity equivalence is proven.
- After a successful web write, update the visible view from the accepted response or refetch the authoritative GET result. The subsequent sync pull informs Flutter and other React sessions. On `422`, `403`, or a skipped staff item, show the write as failed/skipped and do not show a false success.
- On page entry, fetch selected-business data from the API. Start a pull cursor for that business and keep pulling while `hasMore` is true. Persist only the cursor/session metadata in browser storage; persist no second copy of the business database. Poll for remote changes and invalidate relevant cached queries.
- Use one global UID/idempotency key per logical write; do not create a new key on retry. Keep cursors isolated by business and account. A business switch must stop the old poller, clear old business cache, load the new business, and use that business’s cursor.
- Staff use the same sync routes with the staff token. The server’s staff guard blocks ordinary owner collection routes and entity permission enforcement may return a skipped record; the React UI must use the same permission matrix and respect server responses.
- For business profile fields, subscriptions, Razorpay checkout, and compliance credentials, follow their dedicated endpoints. Confirm whether profile edits need a change-log event so every existing client refreshes those settings.

### Cross-client acceptance scenarios

1. Create, edit, and delete a customer in React; confirm Flutter receives each change once, including after retry/restart.
2. Create and edit a product in Flutter; confirm React reflects it after pull/refetch, with no duplicate or stale stock.
3. Create an invoice in React, record a payment in Flutter, then edit/cancel according to allowed lifecycle; verify invoice, line items, ledger, stock, and balances agree on both clients.
4. Create a supported direct REST row and verify the server-row fallback delivers it; then confirm later updates use the change-log path and are not duplicated.
5. Run simultaneous edits to the same record and document last-write/conflict behavior; test a repeated idempotency key and a new key.
6. Switch between two businesses and verify no records, cursor, or cached totals leak across tenants.
7. Test owner and each supported staff role; verify forbidden writes are rejected or explicitly reported as skipped.
8. Exercise multi-page initial sync and incremental pull, including multiple records sharing timestamps, cursor persistence, network interruption, parked failure retry, and `hasMore`.

## 6. Backend/browser gaps to address or explicitly defer



### Required before production web launch

1. **Entity-by-entity mutation parity:** the transactional sync path and server-row fallback already connect supported entities. Verify every web mutation uses the correct path and reproduces Flutter’s quota, numbering, stock, ledger, and conversion effects. Add or amend backend routes/events only where a needed entity has no correct sync/mutation contract; business-profile edits need a change event.
2. **Google web OAuth audience:** provision/configure a web OAuth client ID and add it to server-accepted audiences, if Google login is in launch scope.
3. **Browser session security:** set a production token/cookie policy and CSP; avoid sensitive tokens in persistent browser storage. Define refresh and revocation UX.
4. **HTTPS and browser origin policy:** production API and site need HTTPS; configure explicit CORS allow-list for the website origin. Current repository audit separately identifies HTTP-only API configuration and permissive `origin: true` CORS.
5. **Business-data pagination and search:** current collection reads return full arrays; add pagination/filter/sort contracts before large accounts cause unbounded downloads.
6. **Shared report calculations:** expose server-side report endpoints or reuse rigorously tested calculation logic for statements and accounting totals.
7. **Staff web access:** staff cannot use owner collection endpoints, but the backend allows authenticated sync push/pull. Build staff views on that contract and verify every role’s permission map, redaction, and skipped-write response; amend backend only if the sync contract does not cover a required web workflow.

### Defer until after a stable first release

- Offline browser writes and IndexedDB cache/queue with conflict UX.
- Device-specific biometric, screenshot blocking, alarms, Bluetooth/USB hardware integrations.
- Full GST/e-invoice/e-waybill forms until browser secret handling and provider operations are reviewed.
- Automated imports/exports and advanced backup restore until file compatibility and security are specified.
- Admin portal consolidation; keep admin surface separate.
- Advanced reports until shared calculation sources are available.

## 7. Full web parity target and staged rollout

The target is a complete browser version of Billket’s customer-facing Flutter product, sharing the same accounts, businesses, records, subscriptions, permissions and backend behavior. The parity checklist in Section 2 and API map in Section 3 define the full scope; mobile-only hardware/security functions receive web-appropriate alternatives where possible. Work is delivered in milestones so integration can be verified continuously; features listed in later milestones are deferred in sequence, not removed from the target.

**Existing entitlement:** the current server explicitly gates desktop/web data access to Silver-or-higher plans. Preserve that rule for the first release unless the client changes product policy.

### Shared-product milestones

1. **Foundation and connection:** React shell, design system, API client, login, business selection, entitlement-aware routing, secure browser session, common API schemas, sync cursor/polling and cross-client test harness.
2. **Daily operations:** dashboard, parties, products/inventory, invoices, payments, expenses, purchases, printable documents and notifications appropriate to web.
3. **Full transaction lifecycle:** quotations, sales/purchase orders, challans, sales/purchase returns, conversions, transaction history, recycle-bin behavior, staff roles, search and imports/exports.
4. **Finance, reporting and compliance:** cash/bank, cheques/transfers, all reports and statements, subscriptions, GST, e-invoice/e-way bill, backup and restore, using shared calculation and security contracts.
5. **Parity and release hardening:** responsive/browser alternatives for native-only features, complete cross-client synchronization verification, accessibility, performance, security and production deployment preparation.

Each milestone includes owner and staff permission scenarios, plan gates, tenant isolation, cross-client read/write tests, and desktop/tablet/mobile browser checks. Do not call the web version “fully working” until all applicable Flutter workflows in the parity checklist are implemented or have an agreed browser alternative.

## 8. Prioritized implementation backlog

| Priority | Work item | Acceptance evidence |
|---|---|---|
| P0 | Verify existing shared sync contract end to end | A React-created customer/invoice appears on a Flutter device; a Flutter edit/delete appears in React; no duplicate rows after retry; all changes are scoped to correct business. |
| P0 | Define web authentication/session and OAuth audience | Sign-in, refresh, logout, token revocation and role changes behave correctly; web Google ID token validates against the registered audience; no secrets are shipped in JS bundles. |
| P0 | Establish HTTPS/CORS production contract | Production browser origin uses HTTPS and only approved origins are accepted; preflight and credential behavior are verified. |
| P1 | Create React shell, shared design system, routes and API client | Layout behaves at desktop/tablet/mobile widths; typed API errors, auth expiry, loading/empty states work. |
| P1 | Business switcher, dashboard, parties and inventory read experiences | Correct selected business data displays; switching business cannot leak previous data; search/filter/page size is bounded. |
| P1 | Invoice and purchase/payment mutation workflows | Server/app financial totals and numbering match; idempotent retry creates no duplicate financial document; print output is usable. |
| P1 | Cross-client sync state and recovery | Pull cursor persists per business/session; partial failures are visible and retryable; refresh applies remote edits/deletes. |
| P2 | Core reports, staff and subscriptions | Role/plan-gated data and actions match Flutter behavior; values agree with backend/app fixtures. |
| P2 | Compliance, backup/export and advanced browser capabilities | Secret input is not persisted in browser; generated files restore in supported clients; destructive actions have confirmation. |
| P2 | Production readiness and hosting preparation | CI checks, dependency review, security headers/CSP, accessibility and responsive journeys pass; deploy and rollback steps documented. |

## 9. Evidence reviewed

- Flutter product screens: `app/lib/features/**`, navigation and quick actions in `app/lib/features/shell/app_shell.dart`, More menu in `app/lib/features/more/more_screen.dart`, report list in `app/lib/features/reports/reports_menu_screen.dart`.
- Flutter persistence and sync: `app/lib/data/app_database.dart`, `app/lib/data/repositories.dart`, `app/lib/sync/sync_engine.dart`, `app/lib/core/sync_service.dart`, `app/lib/core/api_client.dart`, `app/lib/core/session.dart`.
- Backend routes/auth/tenant and plan gates: `backend/src/server.ts`, `backend/src/config.ts`, `backend/src/lib/jwt.ts`, `backend/src/lib/rate_limiter.ts`, `backend/src/services/auth.ts`.
- Backend entity mapping, transactional sync and cursor pull: `backend/src/services/sync.ts`; database model and relationships: `backend/prisma/schema.prisma`.
- Subscription rules: `backend/src/services/subscriptionService.ts`; deployment and repository findings: `.github/workflows/*`, `docker-compose.yml`, `docs/ARCHITECTURE.md`, `app/web/index.html`.

## 10. Phase 1 exit status

- **Screen-to-API map:** documented above.
- **Feature parity checklist:** the complete customer-facing Flutter workflow inventory is mapped to existing APIs, sync behavior, native-only alternatives, and staged milestones.
- **Backend changes to evaluate:** no separate web database or wholesale sync redesign is needed. Targeted work may be needed for Google web audience configuration, business-profile change events, browser session/CORS/HTTPS policy, pagination, shared report calculations, or entity-specific workflow gaps.
- **Prioritized backlog:** documented above with acceptance evidence.

This is a repository-based design map, not proof of live production behavior. AWS credentials currently require reauthentication, so live EC2/database state, current CORS behavior, API health and production plan configuration remain unverified.
# Phase 2 deferred implementation backlog

This backlog is intentionally separate from the Phase 2 React shell. Production infrastructure and backend work are deferred at the client's request.

## Before production use

- Serve the web app and API over HTTPS, then configure the API's CORS allowlist for the approved web origin.
- Move browser authentication to a hardened session strategy (prefer secure, HttpOnly, SameSite cookies where the backend supports it); review CSRF, CSP, refresh and logout behavior.
- Configure and verify Google OAuth redirect origins and audience for web; do not ship a client secret to the browser.
- Enforce and visibly represent business ownership and subscription tier restrictions in web routes and API calls; subscription status endpoint contract needs verification.

## Feature implementation dependencies

- Implement typed API modules and query keys per feature, with business-scoped cache invalidation.
- Add backend pagination and advanced search before large tables are enabled.
- Agree on shared financial report calculations with backend/mobile before building reports.
- Extend and test entity-specific sync semantics, conflict handling and idempotent push before enabling web mutations.
- Resolve staff API limitations before staff management is implemented.
- Verify AWS and production configuration in a separately authorized infrastructure phase.
- Add full browser offline support only after defining storage, encryption, conflict and recovery behavior.

## Phase 2 limits

Phase 2 implements the React/Vite shell, login/business-list foundation, typed API transport, per-business sync cursor primitives and a real-data-safe dashboard shell. The navigation map is a roadmap; non-dashboard features are placeholders and must not be represented as complete. No production services or database were changed.
