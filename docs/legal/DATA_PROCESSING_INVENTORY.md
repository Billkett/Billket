# Data processing inventory

Verified against the code on 2026-12-10. "Role": **F** = Billket is the Data Fiduciary (decides why and how); **P** = Billket processes the data for the business that recorded it.

## Data categories

| Category | Source | Purpose | Stored where | Role | Retention | On account deletion |
|---|---|---|---|---|---|---|
| Mobile number (OTP sign-in) | User | Sign-in, account identity | `User.email` as `<phone>@phone.billapp.in`; 2Factor (SMS) | F | While the account exists | Erased |
| Google name and email | Google (app only) | Sign-in | `User` | F | While the account exists | Erased |
| Password hash (legacy email accounts) | User | Sign-in | `User.passwordHash` | F | While the account exists | Erased |
| Terms acceptance (version, time) | User action | Proof of agreement | `User.termsVersion`, `termsAcceptedAt` | F | While the account exists | Erased |
| Business profile (name, owner, phone, email, address, GSTIN, PAN, logo, signature) | User | Bills, GST | `Business` | P (F for plan billing) | While the account exists | Erased (GSTIN, name and state are copied to a retained payment record only if a GSTIN was given and a plan was paid) |
| Customers and suppliers (names, phones, WhatsApp, emails, addresses, GSTINs) | User | Business records | `Customer`, `Supplier` | P | While the account exists | Erased |
| Bills and documents, items, stock, payments, expenses, cheques, bank accounts, ledger | User | Business records | `Invoice`… `LedgerEntry` and child tables | P | While the account exists | Erased |
| Staff (name, phone, role, PIN hash) | Owner | Staff sign-in | `StaffAccount` | P | Until the business is deleted; the PIN hash is erased when staff are removed | Erased |
| GST portal (NIC) username, password and session | User (optional) | E-invoice and e-way bill | `Business.nic*`, encrypted AES-256-GCM, key in AWS Secrets Manager | P | Until changed or deleted | Erased |
| Sync history (every change as JSON) | Apps | Multi-device sync and audit | `SyncQueueItem` | P | While the account exists | Erased |
| Device info (device id and name, platform, app version, pending counts) | App | Sync health, device list | `DeviceSyncStatus`, `InvoiceSeries` | P | While the account exists | Erased |
| Audit log | Server | Accountability | `AuditLog` | P/F | While the account exists | Erased (by business and by actor) |
| Cloud backups (≤ 50 MB files) | User (paid) | Restore | Server disk `backups/tenants/<businessId>` | P | Until deleted | Folder erased |
| Plan orders (order and payment ids, signature, amount, tier, notes) | Razorpay and server | Sell and activate plans; Billket's accounts | `SubscriptionOrder` | F | While the account exists | Paid orders are copied to `RetainedPaymentRecord` (no phone, email or address; signature dropped), then the originals are erased |
| Retained payment record | Deletion | Billket's statutory records | `RetainedPaymentRecord` | F | 8 years after the end of the FY (**proposed**) | Purged daily once expired |
| Deletion log | Deletion | Show deletions happened | `PrivacyRequest` (HMAC of the user id, counts, dates; `userId` only while a failed request is unfinished) | F | Proposed 3 years (owner to confirm; no purge job yet) | n/a |
| Server logs (IP, path, status, user or business id; secrets redacted) | Server | Security, debugging | CloudWatch `/billket/api`, Mumbai | F | **30 days currently** (law suggests ≥180 days, see the compliance report) | Expire naturally; not purged per user |
| App error list | App | Local troubleshooting | Phone only (SharedPreferences) | — | Last 200 entries | Wiped with app data |
| Web session and settings | Web | Sign-in, preferences | Browser sessionStorage and localStorage | — | Tab or browser | Session cleared on deletion |
| Phone working copy (SQLite) | App | Offline-safe UI and caching | Phone | P | Until sign-out or deletion | Wiped on that phone after server success |

## Third-party processors (active)

| Provider | Purpose | Data sent | Region | Policy |
|---|---|---|---|---|
| AWS | Hosting (EC2, Secrets Manager, CloudWatch) | Everything stored | ap-south-1 Mumbai | aws.amazon.com/privacy |
| 2Factor.in | OTP SMS | Phone number | India | 2factor.in |
| Google | Sign-in (app); GSI script on the web | Sign-in details; browser request data | Global | policies.google.com/privacy |
| Razorpay | Plan payments | Amount, plan, business id and **business name** (order notes) | India | razorpay.com/privacy |
| Sandbox.co.in | GSTIN lookup; NIC e-invoice and e-way bill gateway | GSTINs, invoice and transport details, NIC credentials | India | sandbox.co.in |
| NIC / GSTN (government) | E-invoice and e-way bill | Filed documents | India | — |

**Inactive or not processors:**
- Sentry: wired into the web app and server but **off** (no DSN set). It must be added to the policy and this table before it is turned on.
- Hostinger: DNS only.
- GitHub: code only.
- Google Play: distribution.

## Not collected

Location (the permission is removed in the manifest), contacts, SMS or call logs, advertising ID, analytics or tracking.
