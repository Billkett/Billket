#!/usr/bin/env bash
# Rolls the API back to an earlier image, safely.
#   sudo -E deploy/rollback-api.sh            list rollback images and whether each is safe
#   sudo -E deploy/rollback-api.sh <tag>      roll back to bill-app-api:<tag>
# Refuses an image that is older than a "barrier" migration already applied to
# the database (deploy/migration-policy.txt): that server would misread data.
# Only the API image changes; the database is never touched.
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
HISTORY=/home/ubuntu/db-backups/deploy-history.log

exec 9>/var/lock/billket-deploy.lock
flock -n 9 || { echo "A deploy or rollback is running. Try again when it has finished." >&2; exit 1; }

psql_db() { docker exec billket-postgres sh -c "psql -U \"\$POSTGRES_USER\" -d \"\$POSTGRES_DB\" -tAc \"$1\""; }
APPLIED=$(psql_db "select migration_name from _prisma_migrations where finished_at is not null and rolled_back_at is null order by 1")
image_migrations() { docker run --rm --entrypoint sh "$1" -c 'ls prisma/migrations 2>/dev/null' | grep -v '\.toml$' | sort || true; }

# Prints why an image is unsafe, or nothing when it is safe.
unsafe_reason() {
  local missing barriers
  missing=$(comm -23 <(echo "$APPLIED") <(image_migrations "$1") | grep . || true)
  [ -z "$missing" ] && return 0
  # shellcheck disable=SC2086
  barriers=$("$HERE/check-migrations.sh" barriers $missing)
  [ -n "$barriers" ] && echo "older than barrier migration(s): $(echo $barriers)"
  return 0
}

if [ $# -eq 0 ]; then
  echo "Rollback images (newest first):"
  docker images --format '{{.Tag}}' bill-app-api | grep '^rollback-' | sort -r | while read -r tag; do
    why=$(unsafe_reason "bill-app-api:$tag")
    if [ -z "$why" ]; then echo "  $tag   safe"; else echo "  $tag   NOT SAFE: $why"; fi
  done
  exit 0
fi

TARGET="bill-app-api:${1#bill-app-api:}"
docker image inspect "$TARGET" > /dev/null 2>&1 || { echo "No image $TARGET" >&2; exit 1; }
why=$(unsafe_reason "$TARGET")
if [ -n "$why" ]; then
  echo "REFUSED: $TARGET is $why." >&2
  echo "That server would misread data saved since (e.g. a 0.25% GST rate as 0%). Fix forward instead." >&2
  exit 1
fi

STAMP=$(date -u +%Y%m%dT%H%M%SZ)
docker tag bill-app-api:latest "bill-app-api:before-rollback-$STAMP"
docker tag "$TARGET" bill-app-api:latest
docker compose up -d --no-deps api
for _ in $(seq 1 30); do
  if curl -fsS http://localhost:4000/health/ready > /dev/null 2>&1; then
    echo "Rolled back to $TARGET and ready. Previous image kept as bill-app-api:before-rollback-$STAMP"
    echo "$(date -u +%FT%TZ) rollback $STAMP to=$TARGET previous=bill-app-api:before-rollback-$STAMP" >> "$HISTORY"
    exit 0
  fi
  sleep 5
done
echo "$TARGET is not ready after 150 s. Previous image: bill-app-api:before-rollback-$STAMP" >&2
echo "$(date -u +%FT%TZ) rollback $STAMP to=$TARGET NOT READY" >> "$HISTORY"
exit 1
