import sys
from reportlab.lib.pagesizes import A4
from reportlab.lib import colors
from reportlab.lib.units import mm
from reportlab.lib.styles import ParagraphStyle
from reportlab.pdfbase import pdfmetrics
from reportlab.pdfbase.ttfonts import TTFont
from reportlab.platypus import (BaseDocTemplate, Frame, PageTemplate, Paragraph, Spacer, Table, TableStyle,
                                Image, KeepTogether, PageBreak, NextPageTemplate)

out, logo = sys.argv[1], sys.argv[2]
pdfmetrics.registerFont(TTFont('UI', 'C:/Windows/Fonts/segoeui.ttf'))
pdfmetrics.registerFont(TTFont('UIB', 'C:/Windows/Fonts/segoeuib.ttf'))
from reportlab.pdfbase.pdfmetrics import registerFontFamily
registerFontFamily('UI', normal='UI', bold='UIB', italic='UI', boldItalic='UIB')

INK = colors.HexColor('#1B1F3B'); BRAND = colors.HexColor('#3730A3'); BRAND2 = colors.HexColor('#6366F1')
MUTED = colors.HexColor('#5B6178'); LINE = colors.HexColor('#E3E5F0'); SOFT = colors.HexColor('#F3F4FB')
GREEN = colors.HexColor('#0F7B4F'); AMBER = colors.HexColor('#B45309'); GOLD = colors.HexColor('#C99A2E')

st = lambda name, **kw: ParagraphStyle(name, **{'fontName': 'UI', 'textColor': INK, **kw})
H1 = st('h1', fontName='UIB', fontSize=17, leading=22, textColor=BRAND, spaceBefore=4, spaceAfter=6)
H2 = st('h2', fontName='UIB', fontSize=12, leading=16, spaceBefore=10, spaceAfter=3)
BODY = st('b', fontSize=9.6, leading=14)
SMALL = st('s', fontSize=8.4, leading=12, textColor=MUTED)
BUL = st('bul', fontSize=9.6, leading=14, leftIndent=12, bulletIndent=2, spaceAfter=1.5)
CELL = st('c', fontSize=8.8, leading=12.2)
CELLB = st('cb', fontName='UIB', fontSize=8.8, leading=12.2)

W, H = A4
def cover(c, d):
    c.saveState()
    c.setFillColor(BRAND); c.rect(0, H - 118*mm, W, 118*mm, stroke=0, fill=1)
    c.setFillColor(BRAND2); c.circle(W - 25*mm, H - 20*mm, 48*mm, stroke=0, fill=1)
    c.setFillColor(BRAND); c.circle(W - 25*mm, H - 20*mm, 34*mm, stroke=0, fill=1)
    c.setFillColor(GOLD); c.rect(20*mm, H - 118*mm, 34*mm, 2.2*mm, stroke=0, fill=1)
    c.drawImage(logo, 20*mm, H - 40*mm, 16*mm, 16*mm, mask='auto')
    c.setFillColor(colors.white); c.setFont('UIB', 13); c.drawString(39*mm, H - 31*mm, 'Billket')
    c.setFont('UI', 9); c.drawString(39*mm, H - 36*mm, 'Smart Billing. Better Business.')
    c.setFont('UIB', 27); c.drawString(20*mm, H - 70*mm, 'What changed since 1.0.22')
    c.setFont('UI', 13); c.drawString(20*mm, H - 80*mm, 'Android app (version 1.0.23) and the Billket server')
    c.setFont('UI', 9.5); c.setFillColor(colors.HexColor('#C7CAF5'))
    c.drawString(20*mm, H - 92*mm, 'Team summary  ·  14 Dec 2026  ·  branch codex/web-auth-parity')
    c.restoreState()
    footer(c, d, cover_page=True)
def footer(c, d, cover_page=False):
    c.saveState(); c.setStrokeColor(LINE); c.line(18*mm, 14*mm, W - 18*mm, 14*mm)
    c.setFont('UI', 7.5); c.setFillColor(MUTED)
    c.drawString(18*mm, 9.5*mm, 'Billket · changes since 1.0.22 · internal team document')
    c.drawRightString(W - 18*mm, 9.5*mm, f'Page {d.page}'); c.restoreState()

doc = BaseDocTemplate(out, pagesize=A4, leftMargin=18*mm, rightMargin=18*mm, topMargin=16*mm, bottomMargin=20*mm,
                      title='Billket — changes since 1.0.22 (app and server)', author='Billket')
doc.addPageTemplates([
    PageTemplate('cover', [Frame(18*mm, 20*mm, W - 36*mm, H - 140*mm, id='c')], onPage=cover),
    PageTemplate('body', [Frame(18*mm, 20*mm, W - 36*mm, H - 36*mm, id='b')], onPage=footer),
])

def bullets(items): return [Paragraph(t, BUL, bulletText='•') for t in items]
def section(title, intro=None): 
    out = [Paragraph(title, H1)]
    if intro: out.append(Paragraph(intro, SMALL))
    return out
def sub(title, items): return KeepTogether([Paragraph(title, H2)] + bullets(items))
def table(rows, widths, head=True):
    data = [[Paragraph(str(c), CELLB if (head and i == 0) or j == 0 else CELL) for j, c in enumerate(r)] for i, r in enumerate(rows)]
    t = Table(data, colWidths=widths, repeatRows=1 if head else 0)
    style = [('VALIGN', (0,0), (-1,-1), 'TOP'), ('GRID', (0,0), (-1,-1), 0.5, LINE),
             ('TOPPADDING', (0,0), (-1,-1), 5), ('BOTTOMPADDING', (0,0), (-1,-1), 5), ('LEFTPADDING', (0,0), (-1,-1), 6)]
    if head: style += [('BACKGROUND', (0,0), (-1,0), SOFT)]
    for i in range(1 if head else 0, len(rows)):
        if i % 2 == 0: style.append(('BACKGROUND', (0,i), (-1,i), colors.HexColor('#FAFAFD')))
    t.setStyle(TableStyle(style)); return t
def callout(text, color=BRAND):
    t = Table([[Paragraph(text, BODY)]], colWidths=[W - 36*mm])
    t.setStyle(TableStyle([('BACKGROUND', (0,0), (-1,-1), SOFT), ('LINEBEFORE', (0,0), (0,-1), 3, color),
                           ('TOPPADDING', (0,0), (-1,-1), 8), ('BOTTOMPADDING', (0,0), (-1,-1), 8), ('LEFTPADDING', (0,0), (-1,-1), 10)]))
    return t

s = []
# ---- Cover page content
s += [Paragraph('At a glance', H1)]
s.append(table([
    ['', 'Android app', 'Server (API)'],
    ['Files changed', '104', '72'],
    ['Lines', '+5,850 / −1,580', '+8,450 / −670'],
    ['Where it is', 'Branch codex/web-auth-parity. Goes to phones with 1.0.23 (build 39).', 'Live on api.billket.com now (last update 14 Dec).'],
    ['Tests', '599 app tests pass', 'All server tests pass; GitHub checks every push'],
], [32*mm, 69*mm, 73*mm]))
s.append(Spacer(1, 8))
s.append(callout('<b>The big picture.</b> Billket is now fully online. The phone app, the new web app (app.billket.com) and '
                 'the server share one business: one series of bill numbers, live updates between devices within a second, '
                 'and every figure on the web worked out by the server.'))
s.append(Spacer(1, 6))
s.append(Paragraph('<b>Still needed to release 1.0.23:</b> the Play upload key to build the signed .aab, then testing on real phones.', SMALL))
s += [NextPageTemplate('body'), PageBreak()]

# ---- App
s += section('Part 1 — Android app', 'Everything below reaches phones with 1.0.23 (build 39). Baseline: 1.0.22 on fix/multi-device-sync.')
s.append(sub('1. Online only', [
    'New <b>"No internet" screen</b> that covers the whole app when there is no connection and lets you back in by itself.',
    'It checks that <b>Billket\'s server actually answers</b>, not only that Wi-Fi is on. This fixes "No internet" showing while the internet worked.',
    'Every save goes to the server straight away. The <b>"Saving…" badge</b> shows only while something is uploading, without flickering.',
    'After saving a bill, a message confirms it was saved to the cloud. If the server refuses something (for example a bill for a product deleted on another phone), Home shows it, so nothing is lost unnoticed.',
]))
s.append(sub('2. Several phones and the web', [
    '<b>Live updates:</b> a change on another phone or on the web shows up within about a second.',
    '<b>Bill numbers come from the server</b>, one at a time, so two phones (or a phone and the web) never get the same number. A number you type yourself is kept.',
    'New <b>Devices</b> screen: every phone of the business with its last sync; you can name this phone.',
    'New full-screen <b>sync progress</b> screen for big uploads and downloads.',
    'Leaving the app uploads anything waiting; coming back syncs straight away.',
    '<b>Sign-in fixes:</b> no second empty copy of the business; no setup form flashing then jumping to Home; the Play test account loads its business from the server instead of creating repeated demo data (this caused the repeated customers and the dashboard mismatch); a repair for phones that already had the empty copy.',
    'Products come only from sync, so they are never duplicated.',
]))
s.append(sub('3. Money and data rules', [
    'A bill already sent to the GST portal (e-invoice IRN or e-way bill) can\'t be changed on the phone alone.',
    '<b>Customer statement</b> redone: every money movement oldest first, opening balance on top, each bill once (tap to open), running balance after every row.',
    'Amounts on printed bills always show two decimals, so they line up.',
    '<b>Removed "Load sample data"</b> from business setup, so fake data can\'t enter a real business\'s reports and GST.',
    'The Play test store is recognised <b>only by its number 9999999999</b>. A shop merely named "Billket Superstore" no longer gets unlimited phones or plan-limit exemptions.',
    'Parties deleted on one phone stay hidden on the others.',
]))
s.append(sub('4. Plans', [
    'The <b>web app is Gold and Business Pro only</b>. Free, Starter and Silver are phone only. All plan text and upgrade screens say so.',
    'Plans page redesigned: the plan above yours first, yearly price before GST from the same table the checkout uses, "about ₹X a month", bottom overflow fixed.',
    'Upgrade sheet and free-plan dialog tidied up.',
]))
s.append(sub('5. Account deletion and legal pages (Google Play requirement)', [
    'New <b>Delete account</b> flow in More: what is deleted and what is kept → type DELETE → confirm it\'s you (OTP or Google, if the sign-in isn\'t recent) → deleted on the server → phone wiped. Nothing on the phone is wiped unless the server confirms.',
    'Privacy Policy and Terms links on sign-in ("You must be 18 or older") and in More.',
]))
s.append(sub('6. Look and layout', [
    '<b>Home:</b> smaller header with profile, notifications and search lined up; "Saved" badge removed from every header; greeting and date update through the day; "No change" in grey instead of a green 0.0%; Reports removed from Quick actions.',
    '<b>More tab:</b> grouped into sections, new account card, cloud status as its own card, extra "More" titles removed, search covers every section.',
    '<b>Reports tab:</b> duplicate title and the extra book icon (which opened a second Reports page) removed; last rows clear the Sale and + buttons.',
    '<b>Bottom bar:</b> outlined icons when not selected, the filled version when selected.',
    '<b>Bottom overflow fixed</b> in sheets, pop-ups and forms (restock prices, customer/supplier form, expense, purchase, quotation, order and note forms).',
    'Messages appear above the keyboard and Save button; list rows show a tap ripple; dates shown as "8 Dec 2026".',
]))
s.append(sub('7. GST portal and build', [
    'e-invoice / e-way bill: waits up to 30 seconds for the government portal and shows clearer errors.',
    'Version <b>1.0.23 (build 39)</b>. A debug build runs without the release key.',
    'New tests: no internet, offline state, live updates, cloud save, other devices, plan limits, sign-in repair, account deletion, sheet overflow. <b>599 app tests pass.</b>',
]))

s.append(PageBreak())
# ---- Server
s += section('Part 2 — Server (API)', 'Live on api.billket.com. Each update backs up the database first and keeps a rollback copy of the previous server.')
s.append(sub('1. One business across phones and web', [
    '<b>Bill numbers handed out by the server</b> (INV-0001, INV-0002…), one series shared by every phone and the web.',
    '<b>Live updates:</b> every open phone and web tab is told within a moment that something changed.',
    '<b>Device status:</b> each phone reports its last sync; the server flags phones whose changes keep being refused.',
    'Safe retries: an upload sent twice never creates a duplicate record.',
    'Business link repair at sign-in, and parties deleted on a phone are hidden everywhere.',
]))
s.append(sub('2. The server does all the money maths', [
    'Bill, estimate/order/note and purchase totals (GST, discounts, rounding, status) and how a payment is split across bills are worked out on the server for the web.',
    'Home figures, reports, GST returns, party statements, balances and Tally exports are built on the server, so big businesses load fast.',
    'There is now <b>one copy</b> of the calculation code (backend/src/reportlib); the web\'s copy was removed. 42 calculation tests moved to the server.',
    '<b>Fixed a double count:</b> a payment that settles an older bill was counted twice in bill balances, statements, cash flow and To Collect. It now counts once and matches the phone app.',
]))
s.append(sub('3. Plans and access', [
    'The web app requires <b>Gold or Business Pro</b>; Free, Starter and Silver get a clear "needs Gold" answer.',
    'Free and Starter: one phone at a time; Silver and above: many phones.',
    'Play test account recognised <b>only by number 9999999999</b>, not by the shop name.',
]))
s.append(sub('4. Account deletion and privacy', [
    'Account deletion in one database transaction, with a preview of what is deleted and kept.',
    'Payment records needed by law are kept (RetainedPaymentRecord) with a "keep until" date; everything else is removed.',
    'Privacy request log for the admin panel, with retry for failed requests.',
    'Terms version and acceptance date stored per user.',
]))
s.append(sub('5. GST portal (e-invoice / e-way bill)', [
    'Requests are built from the server\'s own records instead of trusting what the phone sent (older apps filled gaps with made-up values).',
    'e-way bill verify routes. NIC portal passwords are <b>encrypted</b> with a key kept in AWS Secrets Manager.',
]))
s.append(sub('6. Security, hosting and monitoring', [
    'HTTPS only at api.billket.com; billket.com (no www) redirects to www.',
    'Browser access allowed only from billket.com, www.billket.com and app.billket.com.',
    'Request limits per IP and per user; OTP lock after repeated wrong codes.',
    'Admin panel only at api.billket.com/admin (no longer on billket.com).',
    'Server logs go to AWS CloudWatch (/billket/api, kept 30 days). Error monitoring (Sentry) is built in and switches on when its key is set.',
]))
s.append(sub('7. Database changes', [
    'New tables: <b>PrivacyRequest</b> and <b>RetainedPaymentRecord</b>. New user fields: termsVersion, termsAcceptedAt.',
    'Only additions: nothing changed or deleted. Applied with a proper Prisma migration.',
]))

s.append(Spacer(1, 4))
s.append(Paragraph('Still open', H1))
s.append(table([
    ['Item', 'Who', 'Why it matters'],
    ['Play upload key', 'Whoever built 1.0.22', 'Needed to build the signed .aab for 1.0.23.'],
    ['Company details for legal pages', 'Owner', 'Privacy and Terms show "Draft" until the legal name, address, support email and grievance officer are given.'],
    ['Google sign-in on the web', 'Google Cloud admin', 'Add https://app.billket.com as an allowed origin and share the Web Client ID.'],
    ['Rotate 2Factor and Sandbox keys, AWS MFA', 'Team', 'Security housekeeping before more customers join.'],
    ['Error monitoring key (Sentry)', 'Team', 'So crashes are reported automatically.'],
    ['Test number 9999999999', 'Owner (decided)', 'Kept as Google\'s test account with Business Pro; its OTPs are fixed and guessable.'],
], [42*mm, 34*mm, 98*mm]))

doc.build(s)
print('ok')
