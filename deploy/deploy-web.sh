#!/usr/bin/env bash
# Deploys the Billket website to AWS Amplify Hosting:
#   https://www.billket.com (main address) and https://app.billket.com.
#   billket.com (no www) is redirected to www by nginx on the API server
#   (/etc/nginx/sites-available/zz-billket-apex.conf), because Hostinger DNS
#   cannot point a bare domain at Amplify.
#
# What it does, stopping at the first failure:
#   1. checks, type-checks, lints and tests the web app
#   2. builds it for production (always https://api.billket.com, never localhost)
#   3. refuses to continue if the built files mention a local address
#   4. zips dist/ and uploads it to the Amplify app, then waits for it to go live
#
# Needs: Node 22+, the AWS CLI logged in (`aws login`) with access to Amplify.
# Run from the repository root:  bash deploy/deploy-web.sh
# Rollback: Amplify console > billket-web > main > Deployments > pick an older one > Redeploy.
set -euo pipefail

# MOVED (13 Dec 2026): the website and web app now live in https://github.com/Billkett/Billket_web,
# which deploys itself on every push to main. This copy of web/ is no longer deployed, so uploading
# it would replace the live site with older code.
if [ "${FORCE_OLD_WEB_DEPLOY:-}" != "yes" ]; then
  echo "The web app moved to github.com/Billkett/Billket_web, which deploys on push to main." >&2
  echo "Not deploying this old copy. (Set FORCE_OLD_WEB_DEPLOY=yes only in an emergency.)" >&2
  exit 1
fi

APP_ID="${AMPLIFY_APP_ID:-d3h518n9awvyey}"
BRANCH="${AMPLIFY_BRANCH:-main}"
REGION="${AWS_REGION:-ap-south-1}"

cd "$(dirname "$0")/../web"

step() { echo; echo "==> $*"; }

step "1/4 Checks"
[ -d node_modules ] || npm ci --no-audit --no-fund
npm run docs:check
npm run typecheck
npm run lint
npm test

step "2/4 Production build"
rm -rf dist
# Live settings only for the build (the tests use their own defaults).
VITE_API_BASE_URL=https://api.billket.com \
VITE_ALLOW_INSECURE_HTTP=false \
VITE_PUBLIC_SITE_URL=https://www.billket.com \
VITE_APP_URL=https://app.billket.com \
  npm run build

step "3/4 No local addresses in the build"
# A real local server always has a port (localhost:4000, 10.0.2.2:4000, ...).
# React Router contains a bare "http://localhost" placeholder that never connects.
if grep -rlE "https?://(localhost|127\.0\.0\.1|10\.0\.2\.2|192\.168\.[0-9.]+):[0-9]+" dist; then
  echo "DEPLOY STOPPED: the build above points at a local address" >&2; exit 1
fi
grep -rq "https://api.billket.com" dist/assets || { echo "DEPLOY STOPPED: API address missing from build" >&2; exit 1; }

step "4/4 Upload to Amplify ($APP_ID/$BRANCH)"
ZIP="$(mktemp -d)/site.zip"
node -e '
const fs = require("fs"), path = require("path"), zlib = require("zlib");
// Minimal zip writer (deflate), so no extra tools are needed on Windows.
const files = []; const walk = d => fs.readdirSync(d, { withFileTypes: true }).forEach(e => {
  const p = path.join(d, e.name); e.isDirectory() ? walk(p) : e.name !== "_redirects" && files.push(p) });
walk("dist");
const crcTable = Array.from({ length: 256 }, (_, n) => { let c = n; for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1; return c >>> 0 });
const crc32 = b => { let c = 0xffffffff; for (const x of b) c = crcTable[(c ^ x) & 0xff] ^ (c >>> 8); return (c ^ 0xffffffff) >>> 0 };
const parts = [], central = []; let offset = 0;
for (const f of files) {
  const name = Buffer.from(path.relative("dist", f).split(path.sep).join("/"));
  const data = fs.readFileSync(f), comp = zlib.deflateRawSync(data), crc = crc32(data);
  const h = Buffer.alloc(30); h.writeUInt32LE(0x04034b50, 0); h.writeUInt16LE(20, 4); h.writeUInt16LE(8, 8);
  h.writeUInt32LE(crc, 14); h.writeUInt32LE(comp.length, 18); h.writeUInt32LE(data.length, 22); h.writeUInt16LE(name.length, 26);
  parts.push(h, name, comp);
  const c = Buffer.alloc(46); c.writeUInt32LE(0x02014b50, 0); c.writeUInt16LE(20, 4); c.writeUInt16LE(20, 6); c.writeUInt16LE(8, 10);
  c.writeUInt32LE(crc, 16); c.writeUInt32LE(comp.length, 20); c.writeUInt32LE(data.length, 24); c.writeUInt16LE(name.length, 28); c.writeUInt32LE(offset, 42);
  central.push(c, name); offset += 30 + name.length + comp.length;
}
const cd = Buffer.concat(central), end = Buffer.alloc(22);
end.writeUInt32LE(0x06054b50, 0); end.writeUInt16LE(files.length, 8); end.writeUInt16LE(files.length, 10);
end.writeUInt32LE(cd.length, 12); end.writeUInt32LE(offset, 16);
fs.writeFileSync(process.argv[1], Buffer.concat([...parts, cd, end]));
console.log(files.length + " files zipped");
' "$ZIP"

DEPLOYMENT=$(aws amplify create-deployment --region "$REGION" --app-id "$APP_ID" --branch-name "$BRANCH" --output json)
JOB=$(node -e 'console.log(JSON.parse(process.argv[1]).jobId)' "$DEPLOYMENT")
URL=$(node -e 'console.log(JSON.parse(process.argv[1]).zipUploadUrl)' "$DEPLOYMENT")
curl -fsS -T "$ZIP" -H "Content-Type: application/zip" "$URL"
aws amplify start-deployment --region "$REGION" --app-id "$APP_ID" --branch-name "$BRANCH" --job-id "$JOB" > /dev/null

for _ in $(seq 1 60); do
  STATUS=$(aws amplify get-job --region "$REGION" --app-id "$APP_ID" --branch-name "$BRANCH" --job-id "$JOB" --query job.summary.status --output text)
  case "$STATUS" in
    SUCCEED) echo "Live. Deployment job $JOB"; exit 0 ;;
    FAILED|CANCELLED) echo "DEPLOY FAILED: job $JOB is $STATUS" >&2; exit 1 ;;
  esac
  sleep 5
done
echo "Still deploying after 5 minutes; check job $JOB in the Amplify console." >&2; exit 1
