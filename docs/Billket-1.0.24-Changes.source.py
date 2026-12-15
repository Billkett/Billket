"""Billket 1.0.24 changes document. Run:
python Billket-1.0.24-Changes.source.py OUT.pdf LOGO.png FONT_DIR AAB_SHA256
(FONT_DIR holds DejaVuSans.ttf and DejaVuSans-Bold.ttf)."""
import sys
from reportlab.lib.pagesizes import A4
from reportlab.lib import colors
from reportlab.lib.units import mm
from reportlab.lib.styles import ParagraphStyle
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.pdfbase.pdfmetrics import registerFontFamily
from reportlab.platypus import (BaseDocTemplate, Frame, PageTemplate, Paragraph, Spacer, Table, TableStyle,
                                KeepTogether, PageBreak, NextPageTemplate)
from reportlab.graphics.shapes import Drawing, Rect, String, Line, Polygon

out, logo, fontdir, aab_sha = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
pdfmetrics.registerFont(TTFont('UI', f'{fontdir}/DejaVuSans.ttf'))
pdfmetrics.registerFont(TTFont('UIB', f'{fontdir}/DejaVuSans-Bold.ttf'))
registerFontFamily('UI', normal='UI', bold='UIB', italic='UI', boldItalic='UIB')

INK = colors.HexColor('#1B1F3B'); BRAND = colors.HexColor('#3730A3'); BRAND2 = colors.HexColor('#6366F1')
MUTED = colors.HexColor('#5B6178'); LINE = colors.HexColor('#E3E5F0'); SOFT = colors.HexColor('#F3F4FB')
GREEN = colors.HexColor('#0F7B4F'); AMBER = colors.HexColor('#B45309'); GOLD = colors.HexColor('#C99A2E')
RED = colors.HexColor('#B42318')

st = lambda name, **kw: ParagraphStyle(name, **{'fontName': 'UI', 'textColor': INK, **kw})
H1 = st('h1', fontName='UIB', fontSize=16, leading=21, textColor=BRAND, spaceBefore=4, spaceAfter=6)
H2 = st('h2', fontName='UIB', fontSize=11.5, leading=15, spaceBefore=9, spaceAfter=3)
BODY = st('b', fontSize=9.2, leading=13.5)
SMALL = st('s', fontSize=8.2, leading=11.5, textColor=MUTED)
BUL = st('bul', fontSize=9.2, leading=13.5, leftIndent=12, bulletIndent=2, spaceAfter=1.5)
CELL = st('c', fontSize=8.4, leading=11.6)
CELLB = st('cb', fontName='UIB', fontSize=8.4, leading=11.6)

W, H = A4
CW = W - 36*mm

def footer(c, d):
    c.saveState(); c.setStrokeColor(LINE); c.line(18*mm, 14*mm, W - 18*mm, 14*mm)
    c.setFont('UI', 7.3); c.setFillColor(MUTED)
    c.drawString(18*mm, 9.5*mm, 'Billket · release 1.0.24 · internal team document')
    c.drawRightString(W - 18*mm, 9.5*mm, f'Page {d.page}'); c.restoreState()

def cover(c, d):
    c.saveState()
    c.setFillColor(BRAND); c.rect(0, H - 118*mm, W, 118*mm, stroke=0, fill=1)
    c.setFillColor(BRAND2); c.circle(W - 25*mm, H - 20*mm, 48*mm, stroke=0, fill=1)
    c.setFillColor(BRAND); c.circle(W - 25*mm, H - 20*mm, 34*mm, stroke=0, fill=1)
    c.setFillColor(GOLD); c.rect(20*mm, H - 118*mm, 34*mm, 2.2*mm, stroke=0, fill=1)
    c.drawImage(logo, 20*mm, H - 40*mm, 16*mm, 16*mm, mask='auto')
    c.setFillColor(colors.white); c.setFont('UIB', 13); c.drawString(39*mm, H - 31*mm, 'Billket')
    c.setFont('UI', 9); c.drawString(39*mm, H - 36*mm, 'Smart Billing. Better Business.')
    c.setFont('UIB', 25); c.drawString(20*mm, H - 68*mm, 'Release 1.0.24')
    c.setFont('UI', 12.5); c.drawString(20*mm, H - 78*mm, 'Changes, web to-do list, app structure and test results')
    c.setFont('UI', 9); c.setFillColor(colors.HexColor('#C7CAF5'))
    c.drawString(20*mm, H - 90*mm, '15 Dec 2026  ·  Android 1.0.24 (build 40)  ·  server live on api.billket.com  ·  GitHub main @ latest')
    c.restoreState()
    footer(c, d)

doc = BaseDocTemplate(out, pagesize=A4, leftMargin=18*mm, rightMargin=18*mm, topMargin=16*mm, bottomMargin=20*mm,
                      title='Billket 1.0.24 — changes, web to-do, structure, tests', author='Billket')
doc.addPageTemplates([
    PageTemplate('cover', [Frame(18*mm, 20*mm, CW, H - 140*mm, id='c')], onPage=cover),
    PageTemplate('body', [Frame(18*mm, 20*mm, CW, H - 36*mm, id='b')], onPage=footer),
])

def bullets(items): return [Paragraph(t, BUL, bulletText='•') for t in items]
def section(title, intro=None):
    o = [Paragraph(title, H1)]
    if intro: o.append(Paragraph(intro, SMALL))
    return o
def sub(title, items): return KeepTogether([Paragraph(title, H2)] + bullets(items))
def table(rows, widths, head=True):
    data = [[Paragraph(str(c), CELLB if (head and i == 0) or j == 0 else CELL) for j, c in enumerate(r)] for i, r in enumerate(rows)]
    t = Table(data, colWidths=widths, repeatRows=1 if head else 0)
    style = [('VALIGN', (0, 0), (-1, -1), 'TOP'), ('GRID', (0, 0), (-1, -1), 0.5, LINE),
             ('TOPPADDING', (0, 0), (-1, -1), 4.5), ('BOTTOMPADDING', (0, 0), (-1, -1), 4.5), ('LEFTPADDING', (0, 0), (-1, -1), 6)]
    if head: style += [('BACKGROUND', (0, 0), (-1, 0), SOFT)]
    for i in range(1 if head else 0, len(rows)):
        if i % 2 == 0: style.append(('BACKGROUND', (0, i), (-1, i), colors.HexColor('#FAFAFD')))
    t.setStyle(TableStyle(style)); return t
def callout(text, color=BRAND):
    t = Table([[Paragraph(text, BODY)]], colWidths=[CW])
    t.setStyle(TableStyle([('BACKGROUND', (0, 0), (-1, -1), SOFT), ('LINEBEFORE', (0, 0), (0, -1), 3, color),
                           ('TOPPADDING', (0, 0), (-1, -1), 7), ('BOTTOMPADDING', (0, 0), (-1, -1), 7), ('LEFTPADDING', (0, 0), (-1, -1), 10)]))
    return t

# ---------- diagram helpers ----------
def box(d, x, y, w, h, title, lines=(), fill=SOFT, stroke=BRAND, tcolor=INK):
    d.add(Rect(x, y, w, h, rx=6, ry=6, fillColor=fill, strokeColor=stroke, strokeWidth=1))
    d.add(String(x + w / 2, y + h - 13, title, fontName='UIB', fontSize=8.6, fillColor=tcolor, textAnchor='middle'))
    for i, ln in enumerate(lines):
        d.add(String(x + w / 2, y + h - 25 - i * 10, ln, fontName='UI', fontSize=7, fillColor=MUTED, textAnchor='middle'))
def arrow(d, x1, y1, x2, y2, label=None, both=False, color=BRAND2):
    d.add(Line(x1, y1, x2, y2, strokeColor=color, strokeWidth=1.2))
    import math
    def head(xa, ya, xb, yb):
        a = math.atan2(yb - ya, xb - xa); s = 5
        d.add(Polygon([xb, yb, xb - s * math.cos(a - 0.45), yb - s * math.sin(a - 0.45),
                       xb - s * math.cos(a + 0.45), yb - s * math.sin(a + 0.45)], fillColor=color, strokeColor=color))
    head(x1, y1, x2, y2)
    if both: head(x2, y2, x1, y1)
    if label:
        d.add(String((x1 + x2) / 2 + 3, (y1 + y2) / 2 + 3, label, fontName='UI', fontSize=6.6, fillColor=MUTED))

def system_diagram():
    w = CW; d = Drawing(w, 250)
    # clients
    box(d, 0, 175, 108, 62, 'Android app (Flutter)', ['1.0.24 · offline-first', 'SQLite on the phone', 'sync queue + retries'])
    box(d, 0, 95, 108, 62, 'Web app (React)', ['app.billket.com', 'repo Billket_web', 'Gold plan and above'])
    box(d, 0, 15, 108, 62, 'Staff phones', ['same app, staff sign-in', 'owner-set permissions', 'delete toggles'])
    box(d, 132, 95, 92, 62, 'nginx (HTTPS)', ['api.billket.com', "Let's Encrypt", 'CORS: billket.com'], fill=colors.white)
    box(d, 248, 150, 150, 87, 'Billket API (Docker)', ['Fastify + TypeScript + Prisma', 'sign-in · OTP · plans', 'sync push / pull · stock · paid',
                                                       'reports for the web', 'limits per phone + account'], fill=colors.HexColor('#EEF0FF'))
    box(d, 248, 55, 150, 68, 'PostgreSQL 16 (Docker)', ['businesses, bills, items,', 'payments, sync log', 'prisma migrate deploy'], fill=colors.HexColor('#EEF0FF'))
    box(d, 248, 2, 150, 38, 'Backups', ['db-backups/ before every deploy'], fill=colors.white, stroke=LINE)
    ex = [('Razorpay', 'plan payments'), ('2Factor', 'OTP SMS'), ('GST Sandbox', 'e-invoice / e-way'), ('Google Play', 'AAB + updates')]
    for i, (t, sub_) in enumerate(ex):
        box(d, w - 76, 197 - i * 50, 76, 40, t, [sub_], fill=colors.white, stroke=LINE)
    arrow(d, 108, 206, 132, 145, both=True)
    arrow(d, 108, 126, 132, 126, both=True)
    arrow(d, 108, 46, 132, 107, both=True)
    arrow(d, 224, 135, 248, 185, both=True)
    arrow(d, 323, 150, 323, 123, both=True)
    arrow(d, 323, 55, 323, 40)
    arrow(d, 398, 195, w - 76, 195, both=True)
    return d

def app_layers_diagram():
    w = CW; d = Drawing(w, 205)
    rows = [
        ('Screens (lib/features/*)', 'Home · Bills · Purchases · Parties · Items · Reports · GST · Staff · More', colors.HexColor('#EEF0FF')),
        ('Core services (lib/core/*)', 'BillingEngine (GST maths) · Session · StaffPermissions · GST reports · Printing/PDF', SOFT),
        ('Repository (lib/data/repositories.dart)', 'one place for every save: permission check → SQLite transaction → sync record', SOFT),
        ('SQLite on the phone (lib/data/app_database.dart)', 'bills, items, parties, ledger, stock moves, recycle bin (12 h), sync_queue', colors.white),
        ('Sync engine (lib/sync/sync_engine.dart)', 'push queued records with stable ids · pull others · retry with back-off · 429 aware', colors.white),
    ]
    for i, (t, s, f) in enumerate(rows):
        y = 205 - (i + 1) * 40
        d.add(Rect(0, y, w, 34, rx=5, ry=5, fillColor=f, strokeColor=BRAND, strokeWidth=0.8))
        d.add(String(8, y + 20, t, fontName='UIB', fontSize=8.4, fillColor=INK))
        d.add(String(8, y + 8, s, fontName='UI', fontSize=7.2, fillColor=MUTED))
    return d

def sync_flow_diagram():
    w = CW; d = Drawing(w, 120)
    steps = [('1. Save', 'bill + its sync record\nin one transaction'), ('2. Push', 'stable uid +\nidempotency key'),
             ('3. Server', 'applies once:\nstock, paid, GST'), ('4. Pull', 'other phones and\nthe web get it'),
             ('5. Apply', 'phone matches by uid,\nstock as a change')]
    bw = (w - 4 * 14) / 5
    for i, (t, s) in enumerate(steps):
        x = i * (bw + 14)
        d.add(Rect(x, 30, bw, 70, rx=6, ry=6, fillColor=SOFT if i % 2 == 0 else colors.HexColor('#EEF0FF'), strokeColor=BRAND, strokeWidth=0.8))
        d.add(String(x + bw / 2, 82, t, fontName='UIB', fontSize=8.6, fillColor=INK, textAnchor='middle'))
        for j, ln in enumerate(s.split('\n')):
            d.add(String(x + bw / 2, 64 - j * 10, ln, fontName='UI', fontSize=7, fillColor=MUTED, textAnchor='middle'))
        if i < 4: arrow(d, x + bw, 65, x + bw + 14, 65)
    d.add(String(0, 10, 'If anything fails, the record stays queued on the phone and is retried; the same record is never applied twice.',
                 fontName='UI', fontSize=7.4, fillColor=MUTED))
    return d

s = []
# ---------- cover ----------
s += [Paragraph('At a glance', H1)]
s.append(table([
    ['', 'Android app', 'Server (API)'],
    ['Version', '1.0.24 (build 40)', 'Live on api.billket.com since 15 Dec, 09:28 UTC'],
    ['Since 1.0.23', '51 files, +1,501 / −328 lines', '18 files, +289 / −36 lines; 2 additive DB migrations'],
    ['Tests', '615 of 615 pass · analyzer clean', '235 of 243 pass (8 old Razorpay / admin-backup tests)'],
    ['Load test', '5 phones, normal and rush hour', '0 failed requests, 0 lost or doubled records'],
    ['GitHub', 'Billkett/Billket: main and codex/web-auth-parity', 'Same commit on both branches'],
], [28*mm, 68*mm, CW - 96*mm]))
s.append(Spacer(1, 7))
s.append(callout('<b>In one line.</b> 1.0.24 keeps Sinan\'s 1.0.23 work (online-only app, live updates, web parity) and adds delete with '
                 'owner-controlled staff permissions, selling below zero stock, GST rates 0.25 % / 3 % / 40 %, "Create anyway" on GST '
                 'exports, Excel lists, and fixes for doubled items and stock that differed between phones.'))
s.append(Spacer(1, 5))
s.append(Paragraph(f'<b>AAB:</b> billket-1.0.24-40.aab · SHA-256 {aab_sha}', SMALL))
s += [NextPageTemplate('body'), PageBreak()]

# ---------- Part 1: changes ----------
s += section('Part 1 — What changed in 1.0.24', 'Each item: what it does, and where to see it (screen in the app, or file in the repo).')
s.append(table([
    ['Change', 'Effect for the shop', 'Where to see it'],
    ['Press-and-hold delete', 'Hold a customer, supplier, item or bill → a sheet with what will be removed, warnings (money or stock still on it) and a red Delete. Bills are cancelled (GST keeps the number); restore within 12 h from Cloud Backup › Recently deleted.',
     'Customers, Suppliers, Items, Bills lists · app/lib/utils/delete_action_sheet.dart'],
    ['Staff delete toggles', 'Owner chooses per staff: Cancel/delete bills, Cancel/delete purchases, Delete customers/suppliers, Delete items. All off by default. The server refuses deletes without the toggle, even from a changed app.',
     'Staff › edit staff · app/lib/core/staff_permissions.dart · backend/src/server.ts (deleteSwitchFor)'],
    ['Sell below zero stock', 'With 5 in stock you can sell 8; the item shows −3 in red and the app warns. A purchase or count brings it back.',
     'New bill · Items list'],
    ['Same stock on every phone', 'Fixed: one phone showed −2 and another 0. An item edit no longer copies a phone\'s old stock figure to the server; the server applies the change.',
     'Items on two phones and the web · backend/src/services/sync.ts'],
    ['No more doubled items / parties', 'Fixed the startup copy that added every item again on a fresh install. A second item with the same name, or a party with the same name and phone, is refused.',
     'Add item / Add customer · app/lib/main.dart · repositories.dart'],
    ['GST rates 0.25 %, 3 %, 40 %', 'Available everywhere a rate is picked (item, bill, quotation, order, purchase, notes). Rates are stored as decimals on phone and server.',
     'Item form · bill line · app/lib/core/billing_engine.dart (kGstRateChoices)'],
    ['"Create anyway" on GST exports', 'GSTR-1, 2B and 3B checks now offer Create anyway next to Review & Fix, so a report can be made even with missing fields.',
     'Reports › GST › any return › PDF / Excel / JSON'],
    ['HSN Summary and GST downloads', 'Download works: opens the phone\'s Save screen, no storage permission; the Excel crash is fixed.', 'Reports › GST › HSN Summary'],
    ['Customers / Suppliers in Excel', 'Download button next to Add: name, phone, GSTIN, address, balance (To receive / Advance).', 'Parties › Customers or Suppliers'],
    ['Web figures match the phone', 'Profit uses each line\'s cost at sale time; cancelled purchases no longer count on the web.', 'Web Home · backend/src/services/reports.ts'],
    ['Cancelled stays cancelled', 'A late upload from an offline phone can no longer bring a cancelled bill or purchase back (or move stock again).', 'backend/src/server.ts (revivesCancelled)'],
    ['Per-phone request limits', 'Each sign-in has its own limit, plus a wider limit per account; 5 phones of one shop no longer slow each other.', 'backend/src/lib/request_limiter.ts'],
    ['More screen', 'Contact us and Rate Billket moved to "Help & feedback", just above Delete account.', 'More'],
    ['Demo account 9999999999', 'Fresh installs no longer create copies: the app retries the server and, if it cannot reach it, keeps the demo on the phone only.',
     'app/lib/features/auth/login_screen.dart'],
], [33*mm, 85*mm, CW - 118*mm]))
s.append(Spacer(1, 6))
s.append(sub('Kept from Sinan (1.0.23, unchanged)', [
    'Online-only app with the "No internet" screen, live updates between devices, server-issued bill numbers, Devices and sync-progress screens.',
    'Plans page (Web from Gold), web sign-in parity, server-side money maths for the web, test store by phone number only.',
]))
s.append(sub('Database changes (additive only, no data removed)', [
    '<b>InvoiceItem.cost</b> (new, empty for old rows) — line cost at sale time for web profit.',
    '<b>gstRate</b> on Product, InvoiceItem, QuotationItem, ReturnItem: whole number → decimal. Every existing value kept (checked on a copy of production first: same counts, same sums).',
    'Before each deploy: database backup in /home/ubuntu/db-backups and a rollback image of the previous server.',
]))

# ---------- Part 2: web to-do ----------
s += [PageBreak()]
s += section('Part 2 — How to make the same changes on the web',
             'For the developer of Billkett/Billket_web. The server already enforces the rules below; the web needs the screens and to send the same records.')
s.append(table([
    ['#', 'Change', 'What to do in the web repo'],
    ['1', 'GST 0.25 / 3 / 40 %', 'Set GST_RATES = [0, 0.25, 3, 5, 12, 18, 28, 40] in src/features/sales/NewInvoice.tsx, documents/DocBuilder.tsx, purchases/PurchaseBuilder.tsx and marketing/LandingPage.tsx (has [0,5,12,18,28]). Keep Number(value) (not parseInt); show rates as "0.25%", "5%" (no ".0"). Tax = round(taxable × rate / 100) in paise. Check src/lib/compliance.ts and settings/BillPreview.tsx accept decimals.'],
    ['2', 'Create anyway', 'In the GST export check (ReportsPage, GSTR-1/2B/3B) show two buttons: "Review & Fix" and "Create anyway"; Create anyway builds the file without the missing fields.'],
    ['3', 'Delete with confirmation', 'Row menu (or long-press on mobile CSS) → same sheet as the app. Send: customer/supplier/product upsert with inactive: 1; bill upsert with status "Cancelled", cancelled: true; purchase op "delete". Never send a hard delete.'],
    ['4', 'Staff delete toggles', 'src/lib/staff.ts already has sales_delete and parties_delete. Add <b>purchases_delete</b> ("Cancel / delete purchases") and <b>items_delete</b> ("Delete items"), off by default. Hide delete buttons without the key; the server answers "skipped / STAFF_NOT_ALLOWED" anyway.'],
    ['5', 'Sell below zero', 'In NewInvoice allow quantity above stock with a warning; show negative stock in red in InventoryPage.'],
    ['6', 'Stock edits', 'Any item save must send originDevice: "web" and the stock change as _stockDelta (StockAdjust.tsx already does). A physical count also sends _stockSet. Never rely on sending the absolute stock.'],
    ['7', 'No duplicates', 'Before creating: refuse an item whose name (trimmed, any case) already exists; refuse a customer/supplier with the same name AND phone.'],
    ['8', 'Excel lists', 'Customers / Suppliers: reuse src/lib/xlsx.ts for a download with the same columns as the app.'],
    ['9', 'HSN Summary download', 'Reports › HSN Summary: Excel/PDF download of the same table.'],
    ['10', 'Restore', 'A cancelled bill is never re-opened: restore creates a new bill with a new number (the server refuses reviving a cancelled one).'],
    ['11', 'Busy server', 'On HTTP 429 read Retry-After, wait, and retry once; show "Server busy, retrying".'],
    ['12', 'Contact', 'Help page: Contact us 6009078127.'],
], [9*mm, 29*mm, CW - 38*mm]))

# ---------- Part 3: structure ----------
s += [PageBreak()]
s += section('Part 3 — How Billket is built', 'One AWS server (EC2, Mumbai) runs nginx, the API and PostgreSQL in Docker. Phones and the web talk only to the API over HTTPS.')
s.append(system_diagram())
s.append(Spacer(1, 8))
s.append(Paragraph('Inside the Android app', H2))
s.append(app_layers_diagram())
s += [PageBreak()]
s.append(Paragraph('How one bill travels', H2))
s.append(sync_flow_diagram())
s.append(Spacer(1, 4))
s.append(table([
    ['Part', 'Technology', 'Code'],
    ['Android app', 'Flutter 3.50.1 (Dart), SQLite (sqflite), Kotlin for the Android build', 'app/'],
    ['Server', 'Node.js, Fastify, TypeScript, Prisma ORM, PostgreSQL 16, Docker Compose, nginx', 'backend/, deploy/deploy-api.sh'],
    ['Web', 'React + TypeScript (Vite)', 'Billkett/Billket_web'],
    ['CI', 'GitHub Actions: app tests, server tests, migration check', '.github/workflows/'],
], [28*mm, 95*mm, CW - 123*mm]))

# ---------- Part 4: tests ----------
s += [PageBreak()]
s += section('Part 4 — Test results', 'All runs on 15 Dec 2026, on the code that is now live and in the AAB.')
s.append(table([
    ['Suite', 'Result', 'Notes'],
    ['App tests (flutter test)', '615 / 615 pass', 'New: delete sheet, staff toggles, 0.25 % end to end, Create anyway, Excel lists, negative stock on two phones and on a phone joining later, duplicate refusal.'],
    ['App analyzer', '0 errors, 0 warnings', 'flutter analyze lib test'],
    ['Server tests', '235 / 243 pass', 'The 8 failures are the same old ones every run: 5 Razorpay tests (need live keys), 1 admin SQLite-backup test, and their 2 parent groups.'],
    ['Migration check', 'Pass', 'Applied to a copy of the production backup: same row counts, same GST-rate sums, 0.25 stored exactly, no drift from the schema.'],
    ['Live deploy check', 'Pass', 'Counts identical before/after (54 businesses, 162 bills, 247 bill lines, 94 customers, 149 items, 46 payments, 47 users); HTTPS healthy; 0 server errors.'],
], [36*mm, 30*mm, CW - 66*mm]))
s.append(Spacer(1, 6))
s.append(Paragraph('k6 load test — one shop, 5 phones (separate test copy of the server, never production)', H2))
s.append(table([
    ['Run', 'Traffic', 'Speed (95 % of requests)', 'Correctness'],
    ['Normal day (5 min)', '358 bills, 126 payments, 17 cancels, 16 retried uploads', 'upload 182 ms · download 33 ms · bill on the other phone in 2.3 s on average', '0 duplicates, paid = payments, stock exact, rates 0.25 / 3 / 40 stored'],
    ['Rush hour (3 min)', '770 bills, 1,745 requests, a bill every ~1 s per phone', 'upload 199 ms · download 349 ms · API CPU 35 %, database 6 %', '0 failed requests'],
    ['Rush, fresh shop (2 min)', '531 bills', 'bill on the other phone in 0.64 s avg (1.34 s p95)', '0 failures, 0 duplicates, stock 0 of 30 items wrong'],
], [30*mm, 45*mm, 52*mm, CW - 127*mm]))
s.append(Spacer(1, 5))
s.append(sub('Bugs the load test found (all fixed and covered by tests)', [
    '5 phones of one shop shared one request limit and got "too many requests" (48 %). Now each sign-in has its own limit plus an account ceiling.',
    'Phones signed in the same second got identical tokens; each sign-in now gets its own session id.',
    'Restoring a cancelled bill could leave stock wrong; a cancelled bill or purchase now stays cancelled, and restore makes a new bill.',
    'Server stock was overwritten by a phone\'s out-of-date stock on item edits (the −2 vs 0 report).',
]))
s.append(Spacer(1, 4))
s.append(Paragraph('Still open', H1))
s.append(table([
    ['Item', 'Who', 'Why'],
    ['Upload billket-1.0.24-40.aab to Play Console', 'Owner', 'Brings these fixes to phones. Phones on 1.0.23 keep working.'],
    ['Old doubled demo items and parties on the server', 'Owner to approve', 'From earlier installs (up to 8 Dec). Not deleted (no-delete rule); can be hidden if you approve.'],
    ['AWS Secrets Manager key, IAM policy, CloudWatch', 'Owner', 'Turns on GST-password encryption and server logs in CloudWatch.'],
], [62*mm, 30*mm, CW - 92*mm]))

doc.build(s)
print('ok')
