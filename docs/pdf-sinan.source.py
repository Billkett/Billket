"""PDF for Sinan: what changed in 1.0.24, how to do the same on the web, very basic architecture.
python pdf-sinan.source.py OUT.pdf LOGO.png FONT_DIR"""
import sys
sys.path.insert(0, '/docs')
from pdf_style import *

out, logo, fontdir = sys.argv[1], sys.argv[2], sys.argv[3]
fonts(fontdir)
doc = make_doc(out, 'Billket 1.0.24 — for Sinan', 'Hi Sinan — 1.0.24',
               'What changed on top of your 1.0.23, and how to do the same on the web',
               '15 Dec 2026 · repo Billkett/Billket, branch main (= codex/web-auth-parity) · server live',
               'Billket · notes for Sinan', logo)

s = []
s += [Paragraph('In one minute', H1)]
s += bullets([
    'All your 1.0.23 work is kept as it was. 1.0.24 is built on top of <b>codex/web-auth-parity</b>.',
    '<b>main</b> is now the default branch on GitHub and equals codex/web-auth-parity (commit d32cba2).',
    'The server is live with everything below. The web (Billkett/Billket_web) still needs the changes in Part 2.',
    'Two additive database migrations were applied: <b>InvoiceItem.cost</b> and <b>gstRate as a decimal</b> (Int → Float). Pull and run <b>npx prisma generate</b>.',
    'Tests: app 615/615, server 235/243 (the same 8 Razorpay / admin-backup failures as before).',
])
s.append(Spacer(1, 6))

# ---- very basic architecture ----
s.append(Paragraph('The app in one picture', H2))
d = Drawing(CW, 150)
box(d, 0, 95, 120, 45, 'Android app', ['Flutter + SQLite'])
box(d, 0, 35, 120, 45, 'Web app', ['React (Billket_web)'])
box(d, 175, 55, 130, 65, 'API server', ['api.billket.com', 'Node + Fastify + Prisma'], fill=TINT)
box(d, 360, 55, CW - 360, 65, 'Database', ['PostgreSQL'], fill=TINT)
arrow(d, 120, 117, 175, 95, 'sync', both=True)
arrow(d, 120, 57, 175, 80, 'HTTPS', both=True)
arrow(d, 305, 87, 360, 87, both=True)
d.add(String(0, 12, 'The phone saves first, then uploads; the server keeps the master copy and tells the other devices; the web reads from the server.',
             fontName='UI', fontSize=7.4, fillColor=MUTED))
s.append(d)
s.append(Paragraph('Rule for every change on any client: <b>never delete data</b> (hide or cancel instead), <b>send stock as a change</b>, '
                   'and <b>give every new record its own uid</b>. The server checks plans and staff permissions again, so the screens are only the first fence.', SMALL))
s += to_body()

# ---- Part 1 ----
s += section('Part 1 — What changed (app + server)')
s.append(table([
    ['#', 'Change', 'Where in the code'],
    ['1', 'Press-and-hold delete for customers, suppliers, items and bills (one sheet with warnings; bills are cancelled, not deleted; restore within 12 h).',
     'app/lib/utils/delete_action_sheet.dart'],
    ['2', 'Staff delete switches: sales_delete, purchases_delete (new), parties_delete, items_delete (new). Off by default. Server refuses deletes, cancels and hides without the switch.',
     'app/lib/core/staff_permissions.dart · backend/src/server.ts (deleteSwitchFor)'],
    ['3', 'Selling below zero stock is allowed (warning; shows −3 in red).', 'repositories.dart finalizeSale'],
    ['4', 'Server stock no longer copies a phone\'s stock number on item edits; it applies _stockDelta, or _stockSet for a count. Fixes −2 on one phone vs 0 on another.',
     'backend/src/services/sync.ts (product case)'],
    ['5', 'No doubles: removed the startup copy of items in main.dart (it uploaded every item again on fresh installs). Same item name, or same party name + phone, is refused. Old copies hidden (87 items, 50 customers).',
     'app/lib/main.dart · repositories.dart · backend/scripts/one-off/'],
    ['6', 'GST rates 0.25 %, 3 %, 40 %; rates are decimals everywhere.', 'billing_engine.dart (kGstRateChoices, gstRateText) · prisma migration'],
    ['7', '"Create anyway" next to "Review & Fix" on GSTR-1, 2B, 3B exports.', 'app/lib/core/gst_reports_service.dart'],
    ['8', 'HSN Summary and all GST downloads fixed (Save dialog, no storage permission).', 'gst_reports_service.dart · hsn_summary_screen.dart'],
    ['9', 'Customers / Suppliers list as Excel.', 'app/lib/features/customers/party_excel_export.dart'],
    ['10', 'Web profit uses InvoiceItem.cost (cost at sale time); cancelled purchases left out of purchases.', 'backend/src/services/reports.ts, reportData.ts'],
    ['11', 'A cancelled bill or purchase stays cancelled: a late upload that would revive it is skipped (ALREADY_CANCELLED).', 'backend/src/server.ts (revivesCancelled)'],
    ['12', 'Rate limits per phone (each sign-in gets a sid in the JWT) plus 1,200/min per account.', 'backend/src/lib/request_limiter.ts, jwt.ts'],
    ['13', 'Demo account: never uploads a new demo copy when the server cannot be reached.', 'app/lib/features/auth/login_screen.dart'],
    ['14', 'More: Contact us and Rate Billket moved to "Help & feedback" above Delete account.', 'more_screen.dart'],
], [8*mm, 104*mm, CW - 112*mm]))

# ---- Part 2 ----
s += [PageBreak()]
s += section('Part 2 — How to do the same on the web (Billkett/Billket_web)',
             'In order of importance. File names are from the current web repo.')

def step(n, title, items): return KeepTogether([Paragraph(f'{n}. {title}', H3)] + bullets(items))

s.append(step(1, 'GST rates 0.25 %, 3 %, 40 %', [
    'Set <b>GST_RATES = [0, 0.25, 3, 5, 12, 18, 28, 40]</b> in src/features/sales/NewInvoice.tsx, documents/DocBuilder.tsx, purchases/PurchaseBuilder.tsx '
    'and marketing/LandingPage.tsx (that one still has [0, 5, 12, 18, 28]).',
    'Keep Number(event.target.value), never parseInt. Show "0.25%", "5%" (no ".0"). Tax in paise: Math.round(taxable × rate / 100).',
    'Check src/lib/compliance.ts and settings/BillPreview.tsx with 0.25 (tax on ₹1000 = ₹2.50).',
]))
s.append(step(2, 'Stock is always sent as a change', [
    'Every item save sends <b>originDevice: "web"</b>. A stock change sends <b>_stockDelta</b>; a typed count also sends <b>_stockSet</b> '
    '(StockAdjust.tsx already does this — copy it into the item edit form if it can change stock).',
    'Do not rely on sending stock as a plain number: the server now ignores it on edits.',
]))
s.append(step(3, 'Staff delete switches', [
    'src/lib/staff.ts has sales_delete and parties_delete. Add <b>purchases_delete</b> ("Cancel / delete purchases") and '
    '<b>items_delete</b> ("Delete items"), both off by default.',
    'Hide every delete / cancel button when the signed-in staff lacks the switch. The owner always has them.',
]))
s.append(step(4, 'Delete with confirmation (same records as the app)', [
    'Row menu → "Delete" → a confirm sheet with warnings (balance or stock left).',
    'Customer / supplier / item: upsert with <b>inactive: 1</b>. Bill: upsert with <b>status "Cancelled", cancelled: true</b>. Purchase: op <b>"delete"</b>. Never a hard delete.',
    'A skipped answer with lastError <b>STAFF_NOT_ALLOWED</b> or <b>ALREADY_CANCELLED</b> means "not done": show it, do not retry.',
]))
s.append(step(5, 'No duplicates', [
    'Before creating an item: refuse if an active item has the same name (trim, any case).',
    'Before creating a customer / supplier: refuse if one has the same name AND the same phone (same phone with another name is allowed).',
]))
s.append(step(6, 'Sell below zero', [
    'NewInvoice: allow a quantity above stock with a warning; InventoryPage: show negative stock in red.',
]))
s.append(step(7, 'GST exports: "Create anyway"', [
    'In the export check (ReportsPage, GSTR-1 / 2B / 3B) show "Review & Fix" and "Create anyway"; Create anyway builds the file even with missing fields.',
]))
s.append(step(8, 'Downloads', [
    'Customers / Suppliers: Excel with name, phone, WhatsApp, email, GSTIN, PAN, address, opening balance, credit limit, balance (To receive / Advance) — reuse src/lib/xlsx.ts.',
    'HSN Summary: Excel / PDF download of the table.',
]))
s.append(step(9, 'Small ones', [
    'HTTP 429: read Retry-After, wait, retry once, show "Server busy, retrying".',
    'Restoring a cancelled bill makes a <b>new</b> bill with a new number; never re-open the old one.',
    'Help page: Contact us 6009078127.',
]))
s.append(Spacer(1, 6))
s.append(callout('<b>How to test on the web:</b> make a bill on the phone and the web for the same item → stock must match on both. '
                 'Sell below zero → both show the same negative number. Sign in as staff without delete switches → no delete buttons, and '
                 'a forced request comes back "skipped". Try adding the same item twice → refused.', GREEN))

doc.build(s)
print('ok')
