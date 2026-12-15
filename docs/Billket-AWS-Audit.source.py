"""Billket AWS audit PDF.  python X.source.py OUT.pdf LOGO.png FONT_DIR"""
import sys
sys.path.insert(0, '/docs')
from pdf_style import *

out, logo, fontdir = sys.argv[1], sys.argv[2], sys.argv[3]
fonts(fontdir)
doc = make_doc(out, 'Billket AWS audit — 15 Dec 2026', 'AWS audit',
               'Everything running in the Billket AWS account, what it costs, and what to fix first',
               '15 Dec 2026 · all 18 regions checked · read-only (nothing changed) · USD, Mumbai prices',
               'Billket · AWS audit 15 Dec 2026', logo)

def ok(t): return f'<font color="#0F7B4F"><b>OK</b></font> {t}'
def warn(t): return f'<font color="#B45309"><b>FIX</b></font> {t}'
def bad(t): return f'<font color="#B42318"><b>RISK</b></font> {t}'

s = []
s += [Paragraph('Summary', H1)]
s.append(table([
    ['What', 'Found'],
    ['Regions with resources', 'Only Mumbai (ap-south-1). The other 17 regions are empty.'],
    ['EC2 servers', '1 running: t3.large (2 vCPU, 8 GB) "billket-cloud-server", the whole production (API + PostgreSQL + nginx).'],
    ['Databases', 'Production DB = PostgreSQL in Docker on that EC2. Plus 1 RDS "billket-db" (db.t4g.micro) RUNNING but unused: 0 connections in 30 days.'],
    ['S3', '1 bucket billket-web-production: private, encrypted, versioned, EMPTY (0 files).'],
    ['Not used', 'Load balancer, CloudFront, Route 53 (DNS is at Hostinger), ACM, Lambda, ECS, EKS, Lightsail, ElastiCache, DynamoDB, NAT gateway.'],
    ['Cost (before credits)', 'Oct $35.84 · Nov $34.83 · 1-15 Dec $32.48. All paid by AWS credits: $0 charged so far.'],
    ['After credits end', '≈ $95 / month as it runs today; ≈ $78 after the clean-up (idle RDS and spare IP removed, daily backups added).'],
    ['Score', '<b>5 / 10.</b> It works and is fast enough, but one disk failure or a mistaken delete could lose customer data.'],
], [38*mm, CW - 38*mm]))
s.append(Spacer(1, 6))
s.append(callout('<b>Top 3 to do this week:</b> 1) daily automatic backups that live outside the server (EBS snapshots + database dump to S3), '
                 '2) free disk space (84 % full) and stop building apps on the production server, 3) delete the idle RDS (snapshot first) and the spare IP '
                 '(≈ $21 / month).', RED))
s += to_body()

# ---- EC2 ----
s += section('1. EC2 server')
s.append(table([
    ['Item', 'Value', 'Verdict'],
    ['Instance', 'i-0f498a4e2f1b22523 · t3.large · x86_64 · ap-south-1b · running', 'OK'],
    ['Size in use', 'CPU average 1-6 % per day; memory 2.7 of 7.8 GB used', ok('big enough; peaks to 99 % were app builds and load tests')],
    ['CPU credits', 'T3 "unlimited"', warn('long busy periods are billed extra; fine at today\'s load')],
    ['Public IP', 'Elastic IP 13.234.99.66 (api.billket.com)', 'OK'],
    ['Metadata service', 'IMDSv2 required', 'OK'],
    ['Termination protection', 'OFF', warn('turn ON: one click away from deleting production')],
    ['Detailed monitoring', 'OFF (5-minute metrics)', 'OK for now'],
    ['IAM role', 'BillketEC22AuditRole: ReadOnlyAccess + SSM + billket-logs-and-key', ok('least privilege for the app; read-only for audits')],
    ['Also runs', 'Flutter app builds and Docker image builds', bad('builds load the CPU (load 4) and fill the disk while customers sync; move builds to GitHub Actions')],
], [32*mm, 68*mm, CW - 100*mm]))

s += section('2. Disk, backups and snapshots')
s.append(table([
    ['Item', 'Value', 'Verdict'],
    ['Volume', 'vol-0d70579b2ced27acc · gp3 · 40 GB · 3000 IOPS · 125 MB/s', 'OK'],
    ['Free space', '6 GB free of 38 GB (84 % used)', bad('build caches and old images; clean up or grow to 60 GB')],
    ['Encryption', 'Not encrypted; "encrypt new volumes by default" is OFF', warn('encrypt (copy snapshot → encrypted volume); turn default ON')],
    ['Automatic snapshots', 'None (no Data Lifecycle Manager, no AWS Backup plan)', bad('if the disk or the server is lost, so is all data')],
    ['Manual snapshots', '1 · 20 GB · 2 Dec · "before 40GB expansion" · unencrypted', 'old, keep for now'],
    ['Database dumps', 'Made before every deploy into /home/ubuntu/db-backups on the SAME disk', bad('same disk = not a real backup; copy to S3')],
], [32*mm, 68*mm, CW - 100*mm]))

s += section('3. Network and firewall (security group launch-wizard-1)')
s.append(table([
    ['Port', 'Open to', 'Verdict'],
    ['443 HTTPS', 'everyone', 'OK (the API)'],
    ['80 HTTP', 'everyone', warn('keep only for certificate renewal and redirect after old apps update')],
    ['4000', 'everyone', warn('close it: the API listens on 127.0.0.1 only, so nothing answers, but the rule should not exist')],
    ['22 SSH', '6 single IP addresses', warn('OK-ish; better: no SSH, use SSM Session Manager (role already has it)')],
    ['Spare Elastic IP', '15.252.198.103, not attached', warn('release: $3.65 / month for nothing')],
    ['VPC', 'default VPC 172.31.0.0/16, no NAT gateway', 'OK'],
], [26*mm, 44*mm, CW - 70*mm]))

s += section('4. RDS "billket-db"')
s.append(table([
    ['Item', 'Value', 'Verdict'],
    ['Status', 'available (running) · db.t4g.micro · PostgreSQL 18.3 · 20 GB gp2 · encrypted', ''],
    ['Use', '0 connections in the last 30 days; the app has never used it', bad('≈ $17-18 / month for nothing')],
    ['Publicly accessible', 'Yes (but its security group allows no internet traffic)', warn('if kept, set to No')],
    ['Backups', '1-day retention, 3 automatic snapshots, deletion protection OFF', ''],
], [32*mm, 76*mm, CW - 108*mm]))
s.append(para('It was stopped once, but AWS starts a stopped RDS again after 7 days. <b>To end the cost: Actions › Delete, keep a final snapshot.</b> '
              'If the Phase 2 plan (managed database) is chosen later, create a new right-sized one then.'))

s += section('5. S3, secrets, logs and security services')
s.append(table([
    ['Service', 'Found', 'Verdict'],
    ['S3 billket-web-production', 'private (all 4 public blocks ON), AES-256, versioning ON, 0 objects', ok('safe; use it (or a new bucket) for off-server backups')],
    ['Secrets Manager', 'billket/field-encryption-key (9 Dec)', ok('GST portal passwords are encrypted with it; never delete')],
    ['CloudWatch Logs', '/billket/api · 30-day retention · 9.8 MB', 'OK'],
    ['CloudWatch alarms', 'none', bad('nobody is told if the server or disk fails')],
    ['CloudTrail', 'no trail (only the 90-day default history)', warn('add one trail to S3 for a 1-year record of account changes')],
    ['GuardDuty / Config', 'off', warn('GuardDuty ≈ $1-3 / month at this size')],
    ['IAM', '1 user (dev-sinan, last sign-in 14 Dec) · root MFA ON', ok('check dev-sinan has MFA and only the rights needed')],
], [36*mm, 70*mm, CW - 106*mm]))

s += section('6. Money')
s.append(table([
    ['Service (before credits, USD)', 'Oct', 'Nov', '1-15 Dec'],
    ['EC2 compute', '8.33', '8.06', '18.63'],
    ['EC2 other (disk, snapshot)', '1.82', '1.82', '1.95'],
    ['RDS (unused)', '18.24', '17.74', '8.34'],
    ['Public IPv4 addresses', '7.44', '7.20', '3.41'],
    ['Secrets Manager, Cost Explorer', '—', '—', '0.13'],
    ['Total', '35.84', '34.83', '32.48'],
    ['Charged after credits', '0.00', '0.00', '0.00'],
], [70*mm, 30*mm, 30*mm, CW - 130*mm]))
s.append(Spacer(1, 4))
s.append(table([
    ['Full month at list price', 'Today', 'After the clean-up'],
    ['t3.large (730 h)', '65.4', '65.4'],
    ['40 GB gp3 + snapshot', '4.7', '4.7'],
    ['2 public IPv4', '7.3', '3.65'],
    ['RDS db.t4g.micro + storage', '≈ 17.5', '0'],
    ['Daily EBS snapshots (7 kept) + S3 dumps', '0', '≈ 3'],
    ['Secrets, logs, alarms', '≈ 1', '≈ 1.5'],
    ['Total', '≈ $95', '≈ $78'],
], [70*mm, 45*mm, CW - 115*mm]))
s.append(para('Cheaper option once credits end: a <b>t4g.large</b> (Graviton, same 2 vCPU / 8 GB) is ≈ $32.7 / month instead of $65.4, but needs '
              'ARM Docker images; or a 1-year Savings Plan on t3.large saves ≈ 30-40 %.'))

s += section('7. What to do, in order')
s.append(table([
    ['#', 'Action', 'Why', 'Cost'],
    ['1', 'Data Lifecycle Manager: daily snapshot of the 40 GB volume, keep 7, copy to Hyderabad', 'server or disk loss today = data loss', '≈ +$3'],
    ['2', 'Nightly pg_dump to S3 (versioned, 35-day lock), as in the AWS design PDF', 'restore a single mistake, off the server', '< $1'],
    ['3', 'Clean the disk (old Docker images, build caches) and move app builds to GitHub Actions', '84 % full; builds slow the API', '$0'],
    ['4', 'CloudWatch alarms: server down, CPU > 80 % 15 min, disk > 85 %, /health/ready failing, to e-mail/SMS', 'nobody is told today', '≈ $1'],
    ['5', 'Delete RDS billket-db (final snapshot) and release 15.252.198.103', 'unused', '−$21'],
    ['6', 'Close port 4000; termination protection ON; EBS encryption by default ON', 'safety', '$0'],
    ['7', 'Encrypt the root volume (snapshot → encrypted copy → swap, 10 min downtime at night)', 'data at rest', '$0'],
    ['8', 'CloudTrail trail to S3; GuardDuty', 'who changed what; threat alerts', '≈ $2-3'],
    ['9', 'Later, at ≈ 1,500 active phones: 2 API servers + managed DB (the code is now ready: shared limits, live relay, safe migrations)', 'no single point of failure', 'see AWS design PDF'],
], [8*mm, 80*mm, 52*mm, CW - 140*mm]))
s.append(Spacer(1, 4))
s.append(callout('This audit was read-only: the server\'s AWS role can only read, so nothing in AWS was changed. Steps 1-8 are done in the AWS console '
                 'by the owner or the DevOps engineer; the Billket-AWS-Design.pdf has the details.', BRAND))

doc.build(s)
print('ok')
