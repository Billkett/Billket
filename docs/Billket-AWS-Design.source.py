"""Billket — AWS design (fast, secure, never loses data).
python Billket-AWS-Design.source.py OUT.pdf LOGO.png FONT_DIR"""
import sys
sys.path.insert(0, '/docs')
from pdf_style import *

out, logo, fontdir = sys.argv[1], sys.argv[2], sys.argv[3]
fonts(fontdir)
doc = make_doc(out, 'Billket — AWS design', 'Billket — AWS Design',
               'A fast, secure AWS set-up that never loses a bill',
               'Companion to "Billket — App Design" · 15 Dec 2026 · prices: AWS on-demand, Mumbai, USD/month',
               'Billket · AWS design · internal', logo)

s = []
s += [Paragraph('The short version', H1)]
s.append(table([
    ['Step', 'What', 'Why', 'Cost change'],
    ['Phase 0 · this week', 'Lock down and back up the server we have: close unused ports, encrypted disk, off-server backups with point-in-time restore, alarms, Secrets Manager, delete idle resources.',
     'Today one disk failure could lose data; this removes that risk.', '≈ −$15 (idle RDS + spare IP removed, backups added)'],
    ['Phase 1 · next', 'Same single server, but on Graviton (m7g.large), 2 API processes, PostgreSQL tuned, nginx tuned, CloudFront + WAF in front.',
     '≈ 2× the speed and capacity for a lower EC2 price.', '≈ −$15 vs today'],
    ['Phase 2 · at ~1,500 active phones', 'Two API servers in two zones behind a load balancer, managed PostgreSQL (RDS Multi-AZ), Redis for live updates and limits.',
     '99.95 % uptime, no single point of failure, room for ~10,000 phones.', '≈ +$200–230'],
], [30*mm, 70*mm, 46*mm, CW - 146*mm]))
s.append(Spacer(1, 6))
s.append(callout('<b>Recommendation:</b> do Phase 0 now (it is about safety, not speed), Phase 1 within a month, and Phase 2 only when the numbers in '
                 'section 7 say so. Moving to many servers too early costs money and adds failure points without making a small business faster.', GREEN))
s += to_body()

# ===== 1. Today =====
s += section('1. What runs today (checked 15 Dec 2026)')
s.append(table([
    ['Item', 'Today', 'Verdict'],
    ['Server', 'EC2 t3.large (2 vCPU Intel, 8 GB), ap-south-1b, on-demand, $65.4/month', 'Works; Graviton gives the same for $32.7'],
    ['Disk', 'gp3 40 GB, 3000 IOPS, <b>not encrypted</b>; was 94 % full (Docker build cache), now 84 %', 'Too small and unencrypted'],
    ['Database', 'PostgreSQL 16 in Docker on the same server, 12 MB, <b>default settings</b> (shared_buffers 128 MB)', 'Fine for now; needs tuning and real backups'],
    ['Backups', 'pg_dump before each deploy, kept on the same disk; 1 EBS snapshot; no AWS Backup plan', '<b>Not safe:</b> one disk loss = data loss'],
    ['Network', 'Security group: 443 and 80 open, 22 from one IP, <b>4000 open to the world</b> (API is bound to localhost so it is not reachable, but the rule should go)', 'Close 4000; replace SSH with SSM'],
    ['TLS', "nginx + Let's Encrypt for api.billket.com, HTTP/2, auto-renew", 'Good'],
    ['Web app', 'S3 bucket billket-web-production', 'Put CloudFront + OAC in front'],
    ['Secrets', 'In backend/.env on the server', 'Move to Secrets Manager'],
    ['Monitoring', 'JSON logs on disk (rotated); EC2 detailed monitoring off; no alarms', 'Add CloudWatch agent + alarms'],
    ['Idle', 'RDS billket-db (db.t4g.micro, <b>running, unused</b>, ~$15–18/month); spare Elastic IP 15.252.198.103 (~$3.65/month)', 'Snapshot and delete'],
    ['IMDS', 'IMDSv2 required', 'Good'],
], [22*mm, 102*mm, CW - 124*mm]))
s.append(Spacer(1, 5))
s.append(Paragraph('<b>Score today: 5 / 10.</b> Works and is fast for its size, but backups, encryption, monitoring and secrets are below production standard.', BODY))

# ===== 2. Phase 0 =====
s += [PageBreak()]
s += section('2. Phase 0 — make it safe (this week, no downtime except one 10-minute disk swap)')
s.append(table([
    ['#', 'Task', 'How'],
    ['1', 'Close port 4000 and SSH', 'Remove inbound 4000 and 22 from the security group. Connect with <b>SSM Session Manager</b> (attach AmazonSSMManagedInstanceCore to the instance role).'],
    ['2', 'Delete idle resources', 'RDS billket-db: final snapshot, then delete. Release Elastic IP 15.252.198.103.'],
    ['3', 'Off-server backups (RPO 5 min)', 'Install <b>WAL-G</b> (or pgBackRest) in the Postgres container: continuous WAL archive + nightly base backup to S3 bucket billket-db-backups (versioning on, <b>Object Lock 35 days</b>, SSE-KMS). Gives point-in-time restore to any second.'],
    ['4', 'Second copy in another region', 'S3 replication of billket-db-backups to ap-south-2 (Hyderabad).'],
    ['5', 'Disk snapshots', 'AWS Backup plan: daily EBS snapshot, keep 35 days; weekly copy to ap-south-2.'],
    ['6', 'Encrypt the disk', 'Snapshot → copy with encryption (KMS) → new gp3 volume 80 GB → swap at night (≈10 min). Turn on "EBS encryption by default" for the account.'],
    ['7', 'Secrets', 'Move JWT_SECRET, DB password, Razorpay, 2Factor, Sandbox, Google keys to Secrets Manager; the container reads them at start (instance role, least privilege). Rotate the 2Factor and Sandbox keys while doing it.'],
    ['8', 'Field-encryption key', 'Create billket/field-encryption-key in Secrets Manager (already designed in the app; GST portal passwords use AES-256-GCM).'],
    ['9', 'Logs and alarms', 'CloudWatch agent (memory, disk) + docker-compose.cloudwatch.yml for API logs (group /billket/api, 30 days). Alarms → SNS email/SMS: CPU > 70 % for 10 min, memory > 80 %, disk > 75 %, any 5xx burst, health check failing.'],
    ['10', 'Outside health check', 'Route 53 health check on https://api.billket.com/health every 30 s, alarm on 2 failures.'],
    ['11', 'Account security', 'Root MFA, IAM users with MFA, CloudTrail (all regions, to S3), GuardDuty, AWS Config basic rules, billing alarm at $120.'],
    ['12', 'Restore drill', 'Monthly: restore last night\'s backup + WAL to a throwaway container and compare row counts. A backup that was never restored does not count.'],
], [9*mm, 38*mm, CW - 47*mm]))

# ===== 3. Phase 1 =====
s += [PageBreak()]
s += section('3. Phase 1 — make it fast (same single server, ~2× capacity)')
d = Drawing(CW, 200)
box(d, 0, 140, 95, 50, 'Phones / staff', ['Android app'])
box(d, 0, 70, 95, 50, 'Browsers', ['app.billket.com'])
box(d, 115, 70, 90, 120, 'CloudFront', ['+ AWS WAF', 'TLS at the edge', 'web: S3 (OAC)', 'API: no cache,', 'HTTP/2 + HTTP/3'], fill=WHITE)
box(d, 115, 5, 90, 50, 'S3 web bucket', ['private, OAC only'], fill=WHITE, stroke=LINE)
zone(d, 222, 5, 200, 190, 'EC2 m7g.large (Graviton) · encrypted gp3 80 GB')
box(d, 232, 140, 180, 40, 'nginx', ['keepalive upstream · gzip JSON · limit_req'], fill=WHITE)
box(d, 232, 85, 85, 45, 'API worker 1', ['Node 20'], fill=TINT)
box(d, 327, 85, 85, 45, 'API worker 2', ['Node 20'], fill=TINT)
box(d, 232, 15, 180, 60, 'PostgreSQL 16 (tuned)', ['PgBouncer in front', 'WAL-G → S3 every minute'], fill=TINT)
box(d, CW - 62, 60, 62, 70, 'S3 backups', ['Object Lock', '→ Hyderabad'], fill=WHITE, stroke=LINE)
arrow(d, 95, 165, 115, 150); arrow(d, 95, 95, 115, 110); arrow(d, 160, 70, 160, 55)
arrow(d, 205, 160, 232, 160); arrow(d, 290, 140, 275, 130); arrow(d, 355, 140, 370, 130)
arrow(d, 275, 85, 300, 75); arrow(d, 370, 85, 345, 75); arrow(d, 412, 45, CW - 62, 80)
s.append(d)
s.append(Spacer(1, 4))
s.append(table([
    ['Change', 'Detail', 'Gain'],
    ['Graviton', 't3.large ($65.4) → <b>m7g.large</b> ($42.6, 2 vCPU, 8 GB, steady full-speed CPU; recommended) or <b>t4g.large</b> ($32.7, 8 GB, burstable CPU credits — fine at today\'s load). c7g.large has only 4 GB: too little for the database on the same server. Build images for linux/arm64 (docker buildx); Node 20 and postgres:16-alpine run on arm64.',
     '20–40 % faster per request, lower price'],
    ['2 API processes', 'Run two API containers (or Node cluster) behind nginx upstream; today one process uses one core. Live-update hub and rate limits are per process: put the live (SSE) route on one worker with nginx sticky routing, or add Redis now (cache.t4g.micro $11.7).',
     '≈ 2× requests per second'],
    ['PostgreSQL tuning', 'For 8 GB: shared_buffers 2GB, effective_cache_size 5GB, work_mem 16MB, maintenance_work_mem 512MB, wal_compression on, random_page_cost 1.1, max_connections 100 with PgBouncer (transaction mode) in front; autovacuum on SyncQueueItem more often.',
     'Faster reports, steady latency'],
    ['nginx', 'gzip for application/json (comp level 5); upstream keepalive 32; proxy_buffering off only for /sync/live; limit_req per IP as a first fence; ssl_session_cache shared; client_max_body_size 50M only on backup routes.',
     '60–80 % smaller JSON, fewer TLS handshakes'],
    ['CloudFront + WAF', 'CloudFront in front of the web bucket (cache) and the API (no cache, pass Authorization). WAF: AWS managed common + known-bad-inputs rules, rate rule 2,000 req / 5 min per IP, block countries if abuse appears.',
     'Edge TLS near users, attacks stopped before EC2'],
    ['Disk', 'gp3 80 GB, 3000 IOPS / 125 MB/s (raise to 6000 / 250 when DB > 20 GB).', 'Room to grow'],
    ['Housekeeping', 'Weekly docker image prune (keep the last 3 rollback images); move AAB builds off the production server.', 'Disk never fills up'],
], [26*mm, 108*mm, CW - 134*mm]))

# ===== 4. Phase 2 =====
s += [PageBreak()]
s += section('4. Phase 2 — no single point of failure (when section 7 says so)')
d = Drawing(CW, 225)
box(d, 0, 165, 90, 50, 'Users', ['phones · web'])
box(d, 0, 95, 90, 50, 'CloudFront', ['+ WAF + Shield'], fill=WHITE)
box(d, 110, 95, 70, 50, 'ALB', ['HTTPS · ACM', 'health checks'], fill=WHITE)
zone(d, 195, 115, 110, 105, 'ap-south-1a')
zone(d, 315, 115, 110, 105, 'ap-south-1b')
box(d, 205, 160, 90, 45, 'API (ECS/ASG)', ['c7g.large'], fill=TINT)
box(d, 325, 160, 90, 45, 'API (ECS/ASG)', ['c7g.large'], fill=TINT)
box(d, 205, 122, 90, 30, 'Redis primary', [], fill=WHITE)
box(d, 325, 122, 90, 30, 'Redis replica', [], fill=WHITE)
box(d, 205, 40, 220, 60, 'RDS PostgreSQL 16 Multi-AZ', ['db.t4g.medium → m7g.large later · encrypted', 'PITR 35 days · automatic fail-over ~60 s'], fill=TINT)
box(d, CW - 70, 40, 70, 60, 'S3', ['backups, tenant', 'files, logs'], fill=WHITE, stroke=LINE)
box(d, 0, 20, 180, 55, 'Scheduler', ['EventBridge → one task: payments 10 min,', 'daily purge (not on every server)'], fill=WHITE, stroke=LINE)
arrow(d, 45, 165, 45, 145); arrow(d, 90, 120, 110, 120); arrow(d, 180, 125, 205, 180); arrow(d, 180, 125, 325, 182)
arrow(d, 250, 160, 250, 152); arrow(d, 370, 160, 370, 152); arrow(d, 250, 122, 280, 100); arrow(d, 370, 122, 350, 100)
arrow(d, 425, 70, CW - 70, 70)
s.append(d)
s.append(table([
    ['Part', 'Choice', 'Code change needed'],
    ['API servers', 'ECS on Fargate (Graviton) or an Auto Scaling Group of c7g.large, min 2 across two zones; rolling deploys with health checks.', 'None — the API is stateless apart from the items below.'],
    ['Live updates', 'ElastiCache Redis publish/subscribe.', 'Plug Redis into setLiveRelay (hook already exists in liveEvents.ts).'],
    ['Rate limits', 'Redis counters, plus WAF rate rules.', 'Swap the in-memory RequestRateLimiter for a Redis one.'],
    ['Timers', 'EventBridge Scheduler calls an internal job endpoint once.', 'Move reconcilePayments / purgeRetained behind a job route.'],
    ['Database', 'RDS PostgreSQL Multi-AZ (or Aurora PostgreSQL if reads grow); add a read replica for web reports later.', 'DATABASE_URL only; run migrations as a one-off task.'],
    ['Files', 'Tenant backups and exports to S3.', 'Write to S3 instead of /app/backups/tenants.'],
    ['SSE through ALB', 'ALB idle timeout 120 s; the API already sends a ping every few seconds.', 'None.'],
], [26*mm, 80*mm, CW - 106*mm]))

# ===== 5. Security =====
s += [PageBreak()]
s += section('5. Security checklist (all phases)')
s.append(table([
    ['Layer', 'Control'],
    ['Edge', 'CloudFront + WAF managed rules + rate rule; Shield Standard (free); TLS 1.2+ only; HSTS (already on).'],
    ['Network', 'Only 443 (and 80 for redirect / certificate renewal) open; database and Redis in private subnets with no public IP; VPC endpoints for S3 and Secrets Manager.'],
    ['Access', 'No SSH: SSM Session Manager with logging; IAM roles per service, least privilege; MFA everywhere; no access keys on servers.'],
    ['Secrets', 'Secrets Manager (+ KMS); rotation for DB password; app never logs passwords or tokens (already redacted in logs).'],
    ['Data', 'EBS, RDS, S3 encrypted with KMS; backups with Object Lock; GST portal passwords AES-256-GCM in the app database.'],
    ['Detection', 'CloudTrail, GuardDuty, AWS Config, VPC flow logs (sampled), CloudWatch alarms to SMS.'],
    ['App', 'Server already enforces: JWT with per-sign-in session, OTP lock (3 tries / 30 min), per-phone and per-account request limits, CORS only billket.com, staff permissions incl. delete switches, plan checks.'],
    ['Process', 'Every deploy: backup → migrate (stops on failure) → health check → keep rollback image. Monthly restore drill. Quarterly key rotation.'],
], [24*mm, CW - 24*mm]))

# ===== 6. Costs =====
s.append(Spacer(1, 6))
s += section('6. Monthly cost (USD, on-demand, Mumbai)')
s.append(table([
    ['Item', 'Today', 'Phase 0', 'Phase 1', 'Phase 2'],
    ['EC2', '65.4 (t3.large)', '65.4', '42.6 (m7g.large)', '71.6 (2 × c7g.large, DB moved out)'],
    ['Disk gp3', '3.6 (40 GB)', '7.3 (80 GB)', '7.3', '7.3 (2 × 40 GB)'],
    ['Database', 'in EC2', 'in EC2', 'in EC2', '121.9 (RDS db.t4g.medium Multi-AZ) + storage ≈ 10'],
    ['Idle RDS + spare IP', '≈ 19', '0', '0', '0'],
    ['Public IPv4', '3.65', '3.65', '3.65', '≈ 7.3'],
    ['Redis', '—', '—', '11.7 (optional)', '≈ 23.4 (primary + replica)'],
    ['Load balancer', '—', '—', '—', '≈ 20'],
    ['CloudFront + WAF', '—', '—', '≈ 10–15', '≈ 15'],
    ['Backups (S3 + snapshots)', '≈ 1', '≈ 3–5', '≈ 3–5', '≈ 5–8'],
    ['CloudWatch, GuardDuty, misc.', '—', '≈ 8', '≈ 8', '≈ 12'],
    ['<b>Total ≈</b>', '<b>≈ 93</b>', '<b>≈ 90</b>', '<b>≈ 87–93</b>', '<b>≈ 290–320</b>'],
], [44*mm, 26*mm, 26*mm, 30*mm, CW - 126*mm]))
s.append(Paragraph('EC2, RDS and Redis prices are from the AWS price list (15 Dec 2026). Others are estimates; check in the AWS Pricing Calculator. '
                   'A 1-year Savings Plan cuts EC2/RDS by about 30–40 %. GST 18 % is added on the AWS bill in India.', SMALL))

# ===== 7. When to scale =====
s += [PageBreak()]
s += section('7. When to move to the next phase')
s.append(table([
    ['Signal (CloudWatch)', 'Action'],
    ['CPU > 60 % for 30 min at evening peak, or upload p95 > 500 ms', 'Phase 1 if not done; else m7g.xlarge ($85.1, 4 vCPU, 16 GB).'],
    ['Active phones > 1,500, or any customer needs 99.95 %', 'Phase 2.'],
    ['Database > 20 GB or report queries > 1 s', 'Raise gp3 IOPS; in Phase 2 add a read replica for web reports.'],
    ['Disk > 75 %', 'Grow the gp3 volume online (no downtime).'],
    ['Festival season coming', 'One size up for the month (5-minute resize at night), back down after.'],
], [70*mm, CW - 70*mm]))
s.append(Spacer(1, 6))
s += section('8. Step-by-step for the DevOps engineer (Phase 0 + 1)')
s.append(code([
    '1  Security group: delete inbound 4000 and 22. Attach AmazonSSMManagedInstanceCore; test: aws ssm start-session.',
    '2  RDS billket-db: create final snapshot billket-db-final; delete instance. Release EIP 15.252.198.103.',
    '3  KMS key alias/billket. S3 billket-db-backups: versioning, Object Lock (governance, 35 d), SSE-KMS,',
    '   lifecycle to Glacier IR after 90 d, replication to ap-south-2.',
    '4  WAL-G in postgres container: archive_mode=on, archive_command=wal-g wal-push %p; nightly wal-g backup-push.',
    '   Test restore into a throwaway container; compare row counts with production.',
    '5  AWS Backup plan: daily EBS snapshot 35 d + weekly copy to ap-south-2.',
    '6  Secrets Manager: billket/api (JSON of all secrets) + billket/field-encryption-key. Instance role gets',
    '   secretsmanager:GetSecretValue on those two ARNs only. Entrypoint exports them as env vars.',
    '7  CloudWatch agent (mem, disk) + docker-compose.cloudwatch.yml; alarms -> SNS -> owner phone/email.',
    '8  Route 53 health check on /health; CloudTrail + GuardDuty on; billing alarm $120.',
    '9  Build arm64 images (docker buildx --platform linux/arm64); launch m7g.large from an encrypted',
    '   snapshot copy (gp3 80 GB); restore DB from WAL-G; switch Elastic IP 13.234.99.66 at night; keep old',
    '   instance stopped 7 days as rollback.',
    '10 postgresql.conf tuning (section 3), PgBouncer, 2 API containers behind nginx upstream, gzip JSON.',
    '11 CloudFront for app.billket.com (S3 OAC) and api.billket.com (no cache) + WAF; ACM certificate in us-east-1.',
    '12 Run the k6 tests from the repo against a copy; target p95 < 300 ms at 2× today\'s peak.',
]))
s.append(Spacer(1, 6))
s.append(callout('<b>Never during any of this:</b> delete or overwrite customer data, run load tests on the production database, or switch off '
                 'HTTP before old app versions are retired (owner decides). Always: backup first, one change at a time, keep a rollback.', RED))

doc.build(s)
print('ok')
