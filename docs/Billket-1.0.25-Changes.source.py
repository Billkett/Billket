"""Billket 1.0.25 changes PDF.  python X.source.py OUT.pdf LOGO.png FONT_DIR"""
import sys
sys.path.insert(0, '/docs')
from pdf_style import *

out, logo, fontdir = sys.argv[1], sys.argv[2], sys.argv[3]
fonts(fontdir)
doc = make_doc(out, 'Billket 1.0.25 — changes', 'Billket 1.0.25',
               'What changed, what it does for the shop, and where to see it',
               '15 Dec 2026 · app 1.0.25 (build 41) · server deployed 17:47 UTC · repo Billkett/Billket, branch main',
               'Billket 1.0.25 · changes', logo)

s = []
s += [Paragraph('In one minute', H1)]
s += bullets([
    '<b>For shop owners:</b> a loss now reads <b>"Net Loss ₹X"</b> (never a confusing minus profit), stock sold without stock shows the real number '
    '(e.g. <b>-5</b>) while billing, and the app warns before saving a bill <b>below cost</b>.',
    '<b>Profit fix:</b> deleted expenses were still counted in the big Home profit number but not in its own trend; both now use one formula.',
    '<b>Server, ready for more than one API server:</b> login/OTP limits are shared in the database and survive restarts; live updates and report caches reach every server.',
    '<b>Safer deploys:</b> migrations must be additive or reviewed, deploys wait until the database is migrated, and a rollback that would misread data is refused.',
    '<b>No customer data changed.</b> Counts before and after the deploy are identical (54 businesses, 163 bills, 95 customers, 149 items, 46 payments).',
])
s.append(Spacer(1, 4))
s.append(table([
    ['', 'Result'],
    ['App tests', 'All 619 passed (4 new: net loss, -5 stock, below-cost warning)'],
    ['Server tests', '239 / 248 (8 = the old Razorpay / admin-backup tests, 1 PostgreSQL-only test skipped; it passed on a real PostgreSQL)'],
    ['Deploy', 'Ready at 17:47 UTC · 0 server errors · rollback image bill-app-api:rollback-20261215T174453Z'],
    ['Backup before deploy', '/home/ubuntu/db-backups/pre-deploy-20261215T174453Z.dump'],
], [36*mm, CW - 36*mm]))
s += to_body()

s += section('1. App changes (in the 1.0.25 AAB)')
s.append(table([
    ['Change', 'Effect for the shop', 'Where to see it'],
    ['Net Loss shown as a loss', 'Home tile reads "Net Loss ₹X" in red and the P&L bottom line "NET LOSS ₹X". A loss is never hidden as ₹0, '
     'so the owner and the CA see real numbers.', 'Home › This month; Reports › Profit & Loss · dashboard_screen.dart, pl_report_screen.dart'],
    ['One profit formula', 'Deleted (cancelled) expenses no longer lower the big profit number, matching the "vs last month" figure and graphs.',
     'repositories.dart dashboardTotals / dashboardPerformance'],
    ['Real negative stock while billing', 'The item picker shows "Stock -5" in red instead of "Out of stock"; Stock Summary shows "Below zero".',
     'New bill › Add items; Reports › Stock Summary · multi_product_picker_sheet.dart'],
    ['Below-cost warning', 'On Save, lines priced under the item\'s purchase cost are listed: "Desktop: selling at ₹0.00, cost ₹1.00 each". '
     'Buttons: Change price / Save anyway. Discounts and GST-inclusive prices are compared without tax; items with no cost, other units '
     '(box vs piece) and typed lines are skipped.', 'New bill › Save · invoice_builder_screen.dart (belowCostLines)'],
    ['Version', '1.0.25 (build 41), release notes in changelogs/41.txt', 'app/pubspec.yaml'],
], [34*mm, 88*mm, CW - 122*mm]))
s.append(Spacer(1, 4))
s.append(callout('Why the Home showed a minus profit: bill INV-0025 in the demo store sold 3 Desktops at ₹0 that cost ₹1 each. '
                 '₹0 − ₹3 = −₹3. The maths was right; the label was wrong. It now says "Net Loss ₹3".', AMBER))

s += section('2. Server changes (live since 17:47 UTC)')
s.append(table([
    ['Change', 'Effect', 'Where'],
    ['Login / OTP / sign-up / delete-account limits in the database', 'New table RateLimitBucket. All API servers share one count; a restart or deploy no longer lifts a lockout; '
     'parallel attempts are counted exactly (atomic SQL). Old counters are cleaned every 10 min (locked ones are kept).',
     'src/lib/rate_limiter.ts · migration 20261215020000_rate_limit_bucket'],
    ['Per-minute request limits', 'Stay in memory (cheap). With API_INSTANCES=N each server enforces 1/N, so the total stays the same.', 'src/lib/request_limiter.ts'],
    ['Live relay between servers', 'PostgreSQL LISTEN/NOTIFY (no new service). A bill saved on server 2 reaches phones/web on server 1 and clears '
     'server 1\'s 5-minute report cache. Carries only "business X changed", never data. Reconnects by itself. On by default; LIVE_RELAY=off turns it off.',
     'src/services/liveRelayPg.ts, liveEvents.ts, reportRoutes.ts'],
    ['Readiness check', 'GET /health/ready: database answers and every migration this version needs is applied.', 'src/server.ts'],
    ['New library', 'pg 8.23 (official PostgreSQL client)', 'backend/package.json'],
], [40*mm, 92*mm, CW - 132*mm]))

s += section('3. Deploy and rollback safety')
s += bullets([
    '<b>deploy/migration-policy.txt + check-migrations.sh:</b> a migration must be additive (new tables, optional columns, indexes). DROP, RENAME, type changes, '
    'SET NOT NULL or a NOT NULL column without default stop the deploy <b>before</b> the database is touched, unless reviewed and listed.',
    '<b>Barrier:</b> 20261215010000_decimal_gst_rate. Proven on a test database: a server older than 1.0.24 reads a 0.25 % GST item as <b>0 %</b> with no error. '
    'So no rollback past it.',
    '<b>deploy/deploy-api.sh</b> now waits for /health/ready, rolls back automatically only when safe, checks the rolled-back server is ready, never restores data '
    'automatically (that would lose bills saved since), allows one deploy at a time, and logs every deploy to /home/ubuntu/db-backups/deploy-history.log.',
    '<b>deploy/rollback-api.sh:</b> lists saved versions as safe / NOT SAFE and refuses unsafe ones. Today only rollback-20261215T174453Z and '
    'rollback-20261215T092837Z are safe.',
    '<b>CI:</b> every push checks the migration rules and tests the live relay on PostgreSQL.',
])

s += section('4. For the web (Billkett/Billket_web)')
s += bullets([
    'Home and P&L: show <b>"Net Loss ₹X"</b> in red when profit is below zero (never ₹0 or "−₹X" under "Net Profit").',
    'Do not count cancelled expenses in profit.',
    'Item search in New Invoice: show negative stock as the number ("Stock -5"), "Out of stock" only at exactly 0.',
    'Before saving a bill: same below-cost check (price after discount, without GST, vs costAverage or purchasePrice; skip items with no cost).',
    'Nothing else is needed for the server changes: the web already uses the same API.',
])

s += section('5. Files')
s.append(table([
    ['File', 'Where'],
    ['App for Play Console', '/home/ubuntu/billket-1.0.25-41.aab · GitHub release v1.0.25'],
    ['This PDF', 'docs/Billket-1.0.25-Changes.pdf · GitHub release v1.0.25'],
    ['AWS audit', 'docs/Billket-AWS-Audit-2026-12-15.pdf · GitHub release v1.0.25'],
], [40*mm, CW - 40*mm]))

doc.build(s)
print('ok')
