"""Billket — complete app design (for DevOps / architects).
python Billket-App-Design.source.py OUT.pdf LOGO.png FONT_DIR"""
import sys
sys.path.insert(0, '/docs')
from pdf_style import *

out, logo, fontdir = sys.argv[1], sys.argv[2], sys.argv[3]
fonts(fontdir)
doc = make_doc(out, 'Billket — complete app design', 'Billket — App Design',
               'Every feature, the data, the traffic and what the servers must do',
               'Version 1.0.24 · 15 Dec 2026 · written for the DevOps engineer who designs the AWS setup',
               'Billket · complete app design · internal', logo)

s = []
s += [Paragraph('Read this first', H1)]
s.append(para('Billket is a GST billing and stock app for Indian shops (kirana, hardware, electronics, wholesale). '
              'The shop owner and their staff make bills on Android phones; owners on the higher plans also use a web app. '
              'Every phone works <b>offline first</b>: a bill is saved on the phone instantly and uploaded to the server in the background. '
              'The server keeps the master copy, moves stock and money, shares changes with the other phones, and makes GST reports.'))
s.append(Spacer(1, 6))
s.append(table([
    ['Fact', 'Value today (15 Dec 2026)'],
    ['Clients', 'Android app 1.0.24 (Flutter) · web app app.billket.com (React) · staff phones (same app)'],
    ['Server', 'One API (Node.js 20, Fastify, TypeScript, Prisma) + PostgreSQL 16, both in Docker on one EC2 t3.large in Mumbai'],
    ['Size today', '54 businesses · 47 users · 162 bills · 149 items · database 12 MB · 1,220 sync records'],
    ['Code size', 'App: 24 feature areas, 40 core services, 36 phone tables. Server: 105 API routes, 35 database tables'],
    ['Most important rule', '<b>Customer data is never deleted.</b> Bills are cancelled, not removed; deleted items/parties are hidden; '
                            'a customer who returns after 8 months gets the same bills back.'],
    ['Region', 'India only (ap-south-1). Customers expect their data to stay in India.'],
], [36*mm, CW - 36*mm]))
s.append(Spacer(1, 6))
s.append(callout('<b>What this document is for.</b> Part 1 lists every feature (minor to major) and what each one asks of the server. '
                 'Part 2 shows how the system is built. Part 3 describes the traffic and the numbers from load tests. '
                 'Part 4 lists the requirements the AWS design must meet. The companion PDF "Billket — AWS Design" proposes that design.'))
s += to_body()

# ===== Part 1 =====
s += section('Part 1 — Every feature', 'Grouped as the user sees them. "Server" says what each feature needs from the backend.')

def area(title, rows):
    return [Paragraph(title, H2), table([['Feature', 'What the user gets', 'Server']] + rows, [34*mm, 92*mm, CW - 126*mm])]

s += area('1. Sign-in, security and accounts', [
    ['Phone OTP sign-in', 'SMS code via 2Factor; 3 wrong codes lock the number for 30 minutes.', 'POST /auth/phone/otp + /verify, 2Factor'],
    ['Email / password, Google', 'Alternative sign-in; Google ID token checked on the server.', '/auth/*'],
    ['App PIN lock', '4–6 digit PIN to open the app; stored hashed and encrypted on the phone.', 'none (phone only)'],
    ['Staff sign-in', 'Staff use mobile number + PIN given by the owner.', '/auth/staff/*, StaffAccount'],
    ['One phone on Free/Starter', 'Signing in on a second phone signs the first one out with a clear message.', 'session check on every request'],
    ['Sessions', 'JWT access token (each sign-in has its own session id) + refresh token.', 'stateless, signed with JWT_SECRET'],
    ['Encrypted storage', 'Token, PIN hash and plan kept in Android encrypted storage.', '—'],
    ['Delete account', 'Owner can request deletion; a privacy request is recorded; legal records kept as the law requires.', 'PrivacyRequest, RetainedPaymentRecord'],
])
s += area('2. Business set-up', [
    ['Several businesses', 'One owner can run more than one shop and switch between them.', 'Business, x-business-id header'],
    ['Business profile', 'Name, address, state, GSTIN (looked up from the GST portal), PAN, logo, signature.', '/businesses, GST lookup'],
    ['Bill settings', 'Prefixes, themes, terms, bank/UPI details, print sizes, signature crop.', 'synced as settings records'],
    ['Bill numbers', 'Each phone gets its own number series from the server; no two phones clash.', 'InvoiceSeries, /invoice-numbers'],
])
s += area('3. Sales', [
    ['Sales bill (invoice)', 'GST inside the state (CGST+SGST) or outside (IGST), tax-inclusive or not, line and bill discounts, round-off, extra charges, ship-to, PO, vehicle and LR number, reverse charge.', 'Invoice, InvoiceItem'],
    ['Quotation → order → challan → bill', 'Each step converts to the next without re-typing.', 'Quotation, SalesOrder, DeliveryChallan'],
    ['Sales return / credit note', 'Stock comes back, customer balance goes down, GST reversed.', 'Return, ReturnItem'],
    ['Barcode', 'Camera scanner (ML Kit) and USB/Bluetooth scanner guns; only the screen on top receives a scan.', 'none'],
    ['Payment on the bill', 'Cash, UPI, card, bank, cheque, part payment, credit.', 'Payment, LedgerEntry'],
    ['Print and share', 'Thermal 58/80 mm, A5, A4; PDF to WhatsApp; UPI QR code on the bill.', 'none (phone)'],
    ['Sell below zero', 'Allowed with a warning; stock shows negative (e.g. −3).', 'stock moves by change'],
    ['Delete / cancel', 'Press and hold → sheet → cancel (GST keeps the number); restore within 12 hours.', 'status Cancelled, recycle bin'],
])
s += area('4. Purchases', [
    ['Purchase bill', 'Supplier bill with items, GST input, payment; adds stock.', 'Expense (category Purchase)'],
    ['Purchase order', 'Adds no stock until it becomes a purchase bill.', 'PurchaseOrder'],
    ['Debit note / supplier return', 'Stock out, supplier balance down.', 'Return'],
    ['Restock price update', 'After a purchase, offer to update sale/purchase price.', '—'],
])
s += area('5. Parties (customers and suppliers)', [
    ['Customers, suppliers', 'Name, phone, WhatsApp, GSTIN, PAN, address, opening balance, credit limit and period.', 'Customer, Supplier'],
    ['Ledger and statement', 'Every bill and payment, running balance, PDF statement.', 'LedgerEntry, /reports'],
    ['Excel export', 'Download the list with balances.', 'none (phone)'],
    ['No duplicates', 'Same name + same phone refused; two parties may share a number.', 'match on name + phone'],
])
s += area('6. Items and stock', [
    ['Items', 'Name, SKU, barcode (unique, UPC/EAN aware), HSN, unit, GST rate (0, 0.25, 3, 5, 12, 18, 28, 40 %), prices, MRP.', 'Product'],
    ['Units and conversions', 'Box of 12 etc.; stock kept in the base unit.', 'UnitConversion'],
    ['Batches, expiry, serial numbers', 'Batch-wise stock, expiry alerts, serial numbers for electronics.', 'Batch, SerialNumber'],
    ['Stock count / adjust', 'Typed count is exact on every phone; adjustments travel as a change.', '_stockSet / _stockDelta'],
    ['Low stock and expiry alerts', 'Once a day per business, banner on Home.', 'none'],
    ['CSV import', 'Items, customers, suppliers from a spreadsheet.', 'many uploads at once'],
])
s += area('7. Money: payments, cash and bank', [
    ['Payment in / out', 'Linked to bills (oldest first) or kept as advance.', 'Payment (allocations)'],
    ['Cash & Bank hub', 'Cash in hand, bank accounts, transfers, liquid assets.', 'BankAccount, LedgerEntry'],
    ['Cheque register', 'Received/issued cheques; clear (moves money) or bounce.', 'Cheque'],
    ['Quick expenses', 'Rent, salary, etc., with category and mode.', 'Expense'],
])
s += area('8. GST and compliance', [
    ['GSTR-1, GSTR-2B, GSTR-3B', 'Per month; PDF, Excel, JSON (portal format), CSV; check before export with "Review & Fix" or "Create anyway".', 'phone builds them; web uses /reports'],
    ['HSN summary', 'By HSN and rate; Excel/PDF download.', '—'],
    ['e-Invoice (IRN)', 'Sends the bill to the government IRP through Sandbox; QR and IRN printed.', '/einvoice, Sandbox API'],
    ['e-Way bill', 'Generate, update vehicle, cancel; slip print.', '/ewaybill, Sandbox API'],
    ['Portal credentials', 'Stored encrypted with AES-256-GCM; key in AWS Secrets Manager (pending set-up).', 'Secrets Manager'],
])
s += area('9. Reports', [
    ['Day book, P&L, balance sheet, cash flow', 'For any date range; balance sheet balances (assets = liabilities + capital).', 'web: /reports'],
    ['Sales summary, bill-wise profit', 'Profit uses each line\'s cost at the time of sale.', 'InvoiceItem.cost'],
    ['Party statement, stock summary', 'Search by name, SKU, HSN, barcode.', '—'],
    ['Audit trail (MCA)', 'Every change with who and when; cannot be switched off or edited; CSV for auditors.', 'AuditLog'],
    ['Tally Prime export', 'Masters + vouchers XML for import into Tally.', '—'],
])
s += area('10. Staff, plans and cloud', [
    ['Staff roles', 'Owner sets permissions per staff, including four delete switches (bills, purchases, parties, items).', 'enforced again on the server'],
    ['Plans', 'Free ₹0 · Starter ₹799 · Silver ₹1,699 · Gold ₹2,999 (web) · Business Pro ₹4,999 per year + 18 % GST. Upgrade credits what was paid.', 'Razorpay, SubscriptionOrder'],
    ['Plan rules', 'Free: phone only. Starter: cloud backup, one phone. Silver+: sync on several phones. Gold+: web app.', 'checked on every request'],
    ['Sync', 'Offline queue, upload, download, live updates, Devices screen, Problems list.', '/sync/*, SSE live channel'],
    ['Cloud backup / restore', 'Full copy of the business; restore on a new phone.', '/backup, tenant-backups folder'],
    ['Recently deleted', '12-hour recycle bin.', 'txn_recycle_bin records'],
])
s += area('11. Everything else', [
    ['Home dashboard', 'Today and this month: sales, purchases, expenses, profit, to collect, to pay, alerts.', 'web: /reports'],
    ['Reminders', 'Due-date and daily reminders as phone notifications.', 'none'],
    ['Search', 'One search across bills, parties and items.', 'none'],
    ['Languages', 'English, Hindi, Bengali.', 'none'],
    ['Updates and rating', 'In-app update from Google Play; rate prompt after 20 bills.', 'Google Play'],
    ['Help', 'Contact us (6009078127), Rate Billket, legal pages.', 'none'],
    ['Web app', 'app.billket.com for Gold and above: bills, parties, stock, reports with server-calculated figures.', 'same API + S3 static site'],
])

# ===== Part 2 =====
s.append(Spacer(1, 8))
s += section('Part 2 — How it is built')
d = Drawing(CW, 235)
box(d, 0, 165, 110, 58, 'Android app', ['Flutter · SQLite', 'offline queue'])
box(d, 0, 95, 110, 58, 'Web app', ['React · S3 site', 'app.billket.com'])
box(d, 0, 25, 110, 58, 'Staff phones', ['same app', 'limited rights'])
zone(d, 128, 5, 270, 228, 'EC2 t3.large · Docker · ap-south-1b')
box(d, 138, 105, 80, 56, 'nginx', ['TLS 1.2/1.3', 'HTTP/2'], fill=WHITE)
box(d, 238, 130, 150, 85, 'API (Node 20)', ['Fastify · Prisma', 'auth · plans · sync', 'live-update hub (memory)', 'rate limits (memory)', 'timers: payments 10 min'], fill=TINT)
box(d, 238, 45, 150, 70, 'PostgreSQL 16', ['35 tables', 'data in a Docker volume', 'listens on 127.0.0.1'], fill=TINT)
box(d, 138, 15, 80, 50, 'Local disk', ['DB backups', 'tenant backups'], fill=WHITE, stroke=LINE)
for i, (t, sub_) in enumerate([('Razorpay', 'payments'), ('2Factor', 'OTP SMS'), ('Sandbox', 'IRN / e-way'), ('Google', 'sign-in, Play')]):
    box(d, CW - 78, 180 - i * 50, 78, 40, t, [sub_], fill=WHITE, stroke=LINE)
arrow(d, 110, 194, 138, 140, both=True); arrow(d, 110, 124, 138, 130, both=True); arrow(d, 110, 54, 138, 118, both=True)
arrow(d, 218, 140, 238, 165, both=True); arrow(d, 313, 130, 313, 115, both=True); arrow(d, 238, 70, 218, 45)
arrow(d, 388, 185, CW - 78, 195, both=True)
s.append(d)
s.append(Spacer(1, 6))
s.append(sub('Sync protocol (the heart of the app)', [
    '<b>Save:</b> a bill and its sync record are written in one SQLite transaction; a crash can never leave one without the other.',
    '<b>Stable ids:</b> every record has a uid made on the phone; every upload has an idempotency key, so a retry is applied once.',
    '<b>Push:</b> POST /sync/push with a batch; the server applies stock, paid amounts and GST once, and answers per record (synced / skipped / failed).',
    '<b>Pull:</b> GET /sync/pull?since=… returns other devices\' changes in order; phones match by uid.',
    '<b>Live:</b> an SSE channel per business tells open phones and web tabs "something changed" (no data), and they pull.',
    '<b>Rules on the server:</b> plan limits, staff permissions (incl. delete switches), a cancelled bill stays cancelled, stock moves by change not by a phone\'s number, wrong-business uploads refused.',
    '<b>Retries:</b> the phone backs off on errors and on HTTP 429 (Retry-After); nothing is dropped.',
]))
s.append(sub('State kept inside the API process (important for scaling)', [
    'Live-update hub: a Map of listeners. With several API servers it needs Redis publish/subscribe (the code has a LiveRelay hook for it).',
    'Rate limiters (per IP, per phone, per account): in memory. With several servers they must move to Redis or be done at the load balancer / WAF.',
    'Timers: Razorpay reconcile every 10 minutes and a daily purge job; with several servers only one should run them (leader lock or a scheduled task).',
    'Tenant backups are written to a local folder (/home/ubuntu/billket-data/tenant-backups); with several servers they belong in S3.',
    'Everything else is stateless: any API server can answer any request.',
]))
s += [PageBreak()]
s.append(Paragraph('Data', H2))
s.append(table([
    ['Where', 'Tables'],
    ['Phone (SQLite, 36)', 'audit_log, bank_accounts, batches, businesses, cheques, customers, delivery_challans (+items), expenses, '
                           'invoice_customization_settings, invoices (+items), ledger, payments, products, purchase_items, purchase_orders (+items), '
                           'quotations (+items), returns (+items), sales_orders (+items), serial_numbers, staff_members, stock_moves, subscription_orders, '
                           'suppliers, sync_meta, sync_queue, sync_remote_failures, unit_conversions, recycle bin'],
    ['Server (PostgreSQL, 35)', 'User, Business, Customer, Supplier, Product, Invoice, InvoiceItem, Quotation(+Item), SalesOrder(+Item), PurchaseOrder(+Item), '
                                'DeliveryChallan(+Item), Return(+Item), Payment, Expense, StockMove, BankAccount, UnitConversion, Batch, SerialNumber, LedgerEntry, '
                                'SyncQueueItem, AuditLog, Cheque, SubscriptionOrder, RazorpayWebhookEvent, StaffAccount, InvoiceSeries, DeviceSyncStatus, '
                                'PrivacyRequest, RetainedPaymentRecord'],
    ['Biggest growth', 'SyncQueueItem (every change ever made; never deleted) and InvoiceItem. Plan about 5–10 KB per bill including its sync history.'],
    ['Migrations', 'prisma migrate deploy, run as its own step before the API restarts; additive only.'],
], [36*mm, CW - 36*mm]))
s.append(Spacer(1, 6))
s.append(Paragraph('API surface (105 routes)', H2))
s.append(table([
    ['Group', 'Routes', 'Notes'],
    ['/auth', '12', 'OTP, password, Google, staff, refresh, sign-out. Rate-limited hardest.'],
    ['/sync', '7', 'push, pull, live (SSE, long-lived connection), device status. Most of all traffic.'],
    ['/lists, /reports, /calc', '13', 'Web screens: lists with filters, dashboard and GST figures computed on the server.'],
    ['Documents', '≈30', 'invoices, quotations, orders, challans, returns, payments, expenses, purchase orders, cheques, bank accounts, products, customers, suppliers, ledger.'],
    ['/subscription', '6', 'Razorpay order, verify, webhook, upgrade quote.'],
    ['/einvoice, /ewaybill, /gst, /compliance', '9', 'Calls out to Sandbox / GST portal; slow external calls (1–5 s).'],
    ['/backup, /businesses, /invoice-numbers', '11', 'Cloud backup files, business profile, bill-number series.'],
    ['/admin', '18', 'Internal admin tools (password-protected).'],
], [44*mm, 16*mm, CW - 60*mm]))

# ===== Part 3 =====
s += [PageBreak()]
s += section('Part 3 — Traffic and measured performance')
s.append(table([
    ['Pattern', 'What happens'],
    ['Daily curve', 'Shops open about 9:00 and close about 22:00 IST. Peaks around 11:00–13:00 and 18:00–21:00. Nights almost idle.'],
    ['Seasonal', 'Diwali, Eid, wedding season and month-end GST filing (days 1–20) bring 3–5× normal traffic.'],
    ['Per phone', 'One push and one pull about every 30 s while open, one live (SSE) connection, plus a burst after being offline.'],
    ['Payload size', 'Push batches 1–50 records, usually under 20 KB; first download of a big shop can be several MB.'],
    ['Slow external calls', 'e-Invoice / e-way bill / GST lookup wait 1–5 s on government services: must not block other requests.'],
], [30*mm, CW - 30*mm]))
s.append(Spacer(1, 6))
s.append(Paragraph('Measured (k6, separate test copy, never production)', H2))
s.append(table([
    ['Test', 'Result'],
    ['5 phones of one shop, 5 min', 'upload p95 182 ms, download p95 33 ms, 0 failures, 0 duplicates, stock exact'],
    ['Rush hour, 5 phones, a bill every second', '770 bills in 3 min; upload p95 199 ms, download p95 349 ms; API CPU 35 %, DB 6 %'],
    ['5,000 shops × 2 phones every 30 s (1.0.22, 0.9 CPU)', 'about 30 sync cycles/s served; upload p95 2.3 s; 0 lost records; server full at ~1,500–1,800 phones'],
    ['Phone with 15,000 bills', 'save a bill 32 ms; Home 0.19 s'],
], [62*mm, CW - 62*mm]))
s.append(Spacer(1, 6))
s.append(callout('<b>Capacity in one sentence.</b> Today\'s single server (2 vCPU) handles about 1,500–1,800 phones syncing every 30 seconds. '
                 'One API process uses one CPU core; running two processes, tuning PostgreSQL and moving to Graviton roughly doubles that '
                 'before any second server is needed.'))

# ===== Part 4 =====
s.append(Spacer(1, 4))
s += section('Part 4 — What the AWS design must guarantee')
s.append(table([
    ['Requirement', 'Target'],
    ['Never lose or delete customer data', 'Nightly full backup + continuous WAL backup (point-in-time restore); copies off the server and in a second region; backups cannot be deleted for 35 days.'],
    ['Recovery point / time', 'Lose at most 5 minutes of data (RPO ≤ 5 min); back online within 1 hour (RTO ≤ 1 h), later 15 min.'],
    ['Availability', '99.9 % (about 43 minutes down per month), later 99.95 % with two zones.'],
    ['Speed', 'Upload and download p95 under 300 ms in India; web pages under 1 s; live updates within 2 s.'],
    ['Security', 'Only HTTPS 443 open; no SSH from the internet; secrets in Secrets Manager; disks and backups encrypted; WAF; audit logs.'],
    ['Data in India', 'Primary ap-south-1 (Mumbai); disaster copy ap-south-2 (Hyderabad).'],
    ['GST record keeping', 'Bills and audit trail kept at least 6 years after the year (GST law: 72 months).'],
    ['Zero-downtime deploys', 'Backup, migrate, then switch traffic; one-command rollback (today: deploy/deploy-api.sh).'],
    ['Cost', 'Stay under about US$100/month until 2,000 active phones; grow with revenue.'],
], [46*mm, CW - 46*mm]))

doc.build(s)
print('ok')
