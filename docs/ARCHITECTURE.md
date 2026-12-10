# Billket – Features, Technology and Architecture

Billket is a GST billing, inventory and accounting app for Indian small
businesses. It is online-only: every change is saved to Billket's cloud server
as it is made, so several phones (owner and staff) and the web share one business.
The phone keeps a working copy for speed, but the server is the source of truth
and the app is blocked while there is no internet.

## 1. Languages and technology

| Part | Language | Main tools |
|---|---|---|
| Mobile / desktop / web app | **Dart** (~102,000 lines) | Flutter 3.50, sqflite (on-device SQLite), Provider, `pdf` / `printing`, `mobile_scanner`, Razorpay Checkout |
| Cloud server (API) | **TypeScript** on Node.js 20 (~13,600 lines) | Fastify 5, Prisma 5 ORM, Zod validation, JWT auth, Razorpay SDK |
| Database (cloud) | **SQL** – PostgreSQL 16 | Prisma schema, additive manual migrations |
| Database (phone) | **SQL** – SQLite | schema in `app/lib/data/app_database.dart` |
| Android shell | **Kotlin** (Gradle Kotlin DSL) | R8/ProGuard, Play App Signing |
| Hosting | Docker Compose on AWS EC2 (Mumbai) | nginx reverse proxy, `billket-api` + `billket-postgres` containers |
| CI/CD | GitHub Actions (YAML) | `.github/workflows/` |

Outside services: Razorpay (subscriptions), 2Factor (SMS OTP), Sandbox.co.in
(GSTIN lookup, e-invoice / IRN, e-way bill), Google Sign-In.

## 2. Features

**Sales**
- GST invoices (intra-state CGST+SGST, inter-state IGST), bill of supply, discounts, round-off
- Quotations, sales orders, delivery challans → convert to invoice
- Sales returns / credit notes; purchase returns / debit notes
- Print and share PDF: A4, A5 landscape, Tally style, 58/80 mm thermal; UPI payment QR and signed e-invoice QR
- Barcode: camera scanner and USB/Bluetooth hardware scanners

**Purchases & stock**
- Purchase bills, purchase orders, supplier ledger
- Products with HSN, GST rate, units and unit conversions, batches with expiry, serial numbers
- Stock movements, low-stock and out-of-stock alerts, near-expiry alerts
- Bulk CSV import of products and parties

**Parties & money**
- Customers and suppliers with balances, statements and payment reminders
- Payments in/out, partial payments, cheques, bank and cash accounts, transfers
- Expenses; receivables / due-bill dashboard

**GST & compliance**
- GSTR-1 (B2B, B2CL, B2CS, CDNR, HSN) – JSON for the GST portal, CSV and Excel
- GSTR-2/2B reconciliation, GSTR-3B summary for the chosen month
- e-Invoice (IRN + signed QR) and e-Way Bill through Sandbox/NIC
- GSTIN lookup that fills party details

**Reports**
- Day book, sales summary, bill-wise profit, P&L, balance sheet, cash flow
- Stock summary, party statements, audit trail, Tally export

**Business & team**
- Several businesses per account
- Staff with roles and per-feature permissions; staff sign in on their own phone with mobile + PIN
- App PIN lock, sign-out on other phones, login lock after wrong attempts

**Sync, backup & safety**
- Online-only: a change counts as saved once the server has it; no billing without internet
- Multi-device sync (Silver and above) through a sync queue with global record ids
- Cloud backup and restore; 12-hour recycle bin for deleted bills, parties, staff, payments and purchases

**Plans** (per year, before GST): Free ₹0 · Starter ₹799 · Silver ₹1,699 · Gold ₹2,999 · Business Pro ₹4,999. 18% GST is added to every subscription payment (e.g. Starter ₹799 + ₹143.82 = ₹942.82). Subscribers who bought before Dec 2026 keep their plan; an upgrade credits their plan at the price they paid (old Starter ₹579, old Silver ₹1,499). Cloud: every plan saves to the server (online-only) · Starter and above also get cloud backup files · Silver+ several phones and the web.
Upgrades pay only the difference (Starter → Silver = ₹920). Free/Starter: one
phone at a time; Silver and above: many phones.

## 3. System architecture

```mermaid
flowchart LR
  subgraph Phones["Phones / desktop (Flutter app)"]
    UI[Screens] --> Repo[Repository]
    Repo --> SQLite[(SQLite on device)]
    Repo --> Queue[sync_queue]
    Queue --> Engine[SyncEngine]
  end
  Engine -- "HTTP JSON + JWT (HTTPS once a domain is added)" --> Nginx[nginx]
  Nginx --> API[Fastify API · TypeScript]
  API --> PG[(PostgreSQL 16)]
  API --> RZP[Razorpay]
  API --> OTP[2Factor SMS]
  API --> SBX[Sandbox: GSTIN · IRN · e-way bill]
```

**How sync works**
1. Every change on a phone is saved locally and added to `sync_queue` with a global `uid`.
2. `SyncEngine` pushes the queue to `POST /api/v1/sync/push`, then pulls changes
   made by other phones from `/api/v1/sync/pull` (cursor = server time).
3. The server stores each change in `SyncQueueItem` and keeps typed tables
   (Invoice, Customer, StaffAccount …) up to date.
4. Other phones apply the changes by `uid`, so the same record is never duplicated.

**Sign-in**
- Owners: phone OTP, Google or email → JWT with `tokenVersion`. On Free/Starter a new
  sign-in raises `tokenVersion`, which signs the older phone out (`SIGNED_IN_ELSEWHERE`).
- Staff: mobile + PIN against `StaffAccount` → staff JWT limited to their permissions.

## 4. Database architecture

### 4.1 Cloud database (PostgreSQL, 31 tables)

```mermaid
erDiagram
  User ||--o{ Business : owns
  Business ||--o{ Customer : has
  Business ||--o{ Supplier : has
  Business ||--o{ Product : sells
  Business ||--o{ Invoice : issues
  Business ||--o{ Quotation : ""
  Business ||--o{ SalesOrder : ""
  Business ||--o{ DeliveryChallan : ""
  Business ||--o{ PurchaseOrder : ""
  Business ||--o{ Return : ""
  Business ||--o{ Payment : ""
  Business ||--o{ Expense : ""
  Business ||--o{ BankAccount : ""
  Business ||--o{ Cheque : ""
  Business ||--o{ LedgerEntry : ""
  Business ||--o{ StockMove : ""
  Business ||--o{ SyncQueueItem : "sync history"
  Business ||--o{ SubscriptionOrder : pays
  Business ||--o{ StaffAccount : "staff sign-in"
  Business ||--o{ AuditLog : ""
  Customer ||--o{ Invoice : billed
  Customer ||--o{ Quotation : ""
  Customer ||--o{ SalesOrder : ""
  Customer ||--o{ DeliveryChallan : ""
  Supplier ||--o{ PurchaseOrder : ""
  Invoice ||--o{ InvoiceItem : lines
  Invoice ||--o{ LedgerEntry : posts
  Quotation ||--o{ QuotationItem : lines
  SalesOrder ||--o{ SalesOrderItem : lines
  DeliveryChallan ||--o{ DeliveryChallanItem : lines
  PurchaseOrder ||--o{ PurchaseOrderItem : lines
  Return ||--o{ ReturnItem : lines
  Product ||--o{ InvoiceItem : ""
  Product ||--o{ Batch : batches
  Product ||--o{ SerialNumber : serials
  Product ||--o{ UnitConversion : units
  Product ||--o{ StockMove : movements
```

| Group | Tables | Purpose |
|---|---|---|
| Accounts | `User`, `Business`, `StaffAccount`, `AuditLog` | owners, businesses, staff sign-in (mobile + hashed PIN, permissions, tokenVersion), who did what |
| Parties | `Customer`, `Supplier` | contact, GSTIN, state, opening balance |
| Catalogue | `Product`, `Batch`, `SerialNumber`, `UnitConversion`, `StockMove` | items, HSN, GST rate, stock |
| Sales documents | `Invoice`/`InvoiceItem`, `Quotation`/`QuotationItem`, `SalesOrder`/`SalesOrderItem`, `DeliveryChallan`/`DeliveryChallanItem`, `Return`/`ReturnItem` | header + line items |
| Purchases | `PurchaseOrder`/`PurchaseOrderItem` (bills travel through the sync history) | |
| Money | `Payment`, `Expense`, `BankAccount`, `Cheque`, `LedgerEntry` | double-entry style ledger per bill |
| Sync | `SyncQueueItem` | every change from every phone: entity, entityId (uid), op, payload, device, status |
| Billing | `SubscriptionOrder`, `RazorpayWebhookEvent` | Razorpay orders, idempotent webhooks |

Rules that keep customer data safe:
- Every table carries `businessId`; every query is scoped to the signed-in business.
- Records synced from phones carry a global `syncUid`, unique per business.
- Money is stored in **paise** (integers), never floating-point rupees.
- Migrations are **additive only** (new tables/columns); nothing is dropped.
- A database dump is taken before every deploy (`/home/ubuntu/db-backups`).

### 4.2 Phone database (SQLite)

Mirrors the cloud model plus local-only tables:
`businesses, customers, suppliers, products, batches, serial_numbers,
unit_conversions, stock_moves, invoices, invoice_items, quotations,
quotation_items, sales_orders, sales_order_items, delivery_challans,
delivery_challan_items, purchase_orders, purchase_order_items, purchase_items,
returns, return_items, payments, expenses, ledger, bank_accounts, cheques,
staff_members, subscription_orders, audit_log, invoice_customization_settings,`
and for sync/safety: `sync_queue` (outbox), `sync_meta` (cursors),
`sync_remote_failures` (changes parked for retry), `recycle_bin` (12-hour restore).

## 5. CI/CD

| Workflow | When | What |
|---|---|---|
| `ci.yml` | every push / pull request | Flutter analyze + all app tests; server typecheck + tests on a throw-away SQLite DB |
| `release-android.yml` | tag `v*` or manual | signed AAB from GitHub secrets, SHA-256, downloadable artifact |
| `deploy-server.yml` | **manual only** | runs CI first → DB backup → rollback tag → rebuild API → health check → automatic rollback if unhealthy |

Secrets needed (Settings → Secrets and variables → Actions):
`ANDROID_KEYSTORE_BASE64, ANDROID_KEYSTORE_PASSWORD, ANDROID_KEY_ALIAS,
ANDROID_KEY_PASSWORD, DEPLOY_HOST, DEPLOY_USER, DEPLOY_SSH_KEY, DEPLOY_PATH`.
No secret is stored in the repository.

## 6. Repository layout

```
app/        Flutter app (lib/core, lib/data, lib/features/*, lib/sync, lib/utils, test/)
backend/    Fastify API (src/server.ts, src/services/*, prisma/, test/)
docs/       this document and change notes
.github/    CI/CD workflows
docker-compose.yml   production stack (api + postgres)
```
