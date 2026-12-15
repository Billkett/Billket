#!/usr/bin/env bash
# Deploys the API server. Each step must succeed or the deploy stops:
#   1. back up the database (and check the file is readable)
#   2. keep the running image as a rollback tag
#   3. build the new images
#   4. check the new migrations against deploy/migration-policy.txt
#      (anything not additive and not reviewed stops the deploy here)
#   5. run database migrations (prisma migrate deploy) as a separate step;
#      if a migration fails, STOP: the old API keeps running untouched
#   6. restart only the API container
#   7. wait for /health/ready (database reachable and fully migrated);
#      if it never gets ready, roll back the image - but only when that is
#      safe: never across a "barrier" migration (an older server would
#      misread the new data). Data is never restored automatically, because
#      that would throw away bills saved since the deploy.
# Every deploy is recorded in /home/ubuntu/db-backups/deploy-history.log.
# Run from the repository root on the server: sudo -E deploy/deploy-api.sh
set -euo pipefail

STAMP=$(date -u +%Y%m%dT%H%M%SZ)
BACKUP_DIR=/home/ubuntu/db-backups
BACKUP="$BACKUP_DIR/pre-deploy-$STAMP.dump"
HISTORY="$BACKUP_DIR/deploy-history.log"
HERE=$(cd "$(dirname "$0")" && pwd)
ROLLBACK_TAG="bill-app-api:rollback-$STAMP"

step() { echo; echo "==> $*"; }
record() { mkdir -p "$BACKUP_DIR"; echo "$(date -u +%FT%TZ) deploy $STAMP $*" >> "$HISTORY"; }
fail() { echo "DEPLOY STOPPED: $*" >&2; record "STOPPED: ${1%%$'\n'*}"; exit 1; }

# Only one deploy or rollback at a time.
exec 9>/var/lock/billket-deploy.lock
flock -n 9 || { echo "Another deploy or rollback is running. Try again when it has finished." >&2; exit 1; }

psql_db() { docker exec billket-postgres sh -c "psql -U \"\$POSTGRES_USER\" -d \"\$POSTGRES_DB\" -tAc \"$1\""; }
applied_migrations() {
  if [ "$(psql_db "select to_regclass('public._prisma_migrations') is not null")" = "t" ]; then
    psql_db "select migration_name from _prisma_migrations where finished_at is not null and rolled_back_at is null order by 1"
  fi
}
image_migrations() { docker run --rm --entrypoint sh "$1" -c 'ls prisma/migrations 2>/dev/null' | grep -v '\.toml$' | sort || true; }

wait_ready() {
  for _ in $(seq 1 30); do
    curl -fsS http://localhost:4000/health/ready > /dev/null 2>&1 && return 0
    sleep 5
  done
  return 1
}

step "1/7 Backing up the database to $BACKUP"
mkdir -p "$BACKUP_DIR"
docker exec billket-postgres sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > "$BACKUP" \
  || fail "database backup failed"
test -s "$BACKUP" || fail "backup file is empty"
docker exec -i billket-postgres pg_restore -l < "$BACKUP" > /dev/null || fail "backup file is not readable"

step "2/7 Keeping the running API image as $ROLLBACK_TAG"
docker tag bill-app-api:latest "$ROLLBACK_TAG" || fail "could not tag the rollback image"

step "3/7 Building the new API and migration images"
docker compose build api || fail "API image build failed"
docker compose --profile migrate build migrate || fail "migration image build failed"

step "4/7 Checking the new migrations"
# One time only: the live database existed before Prisma migrations were used.
# Its structure was checked to equal migration 0_init, so 0_init is recorded as
# already applied instead of being run (running it would fail: tables exist).
HAS_HISTORY=$(psql_db "select to_regclass('public._prisma_migrations') is not null")
HAS_TABLES=$(psql_db "select to_regclass('public.\\\"User\\\"') is not null")
if [ "$HAS_HISTORY" = "f" ] && [ "$HAS_TABLES" = "t" ]; then
  echo "Existing database without migration history: recording baseline 0_init"
  docker compose --profile migrate run --rm migrate npx prisma migrate resolve --applied 0_init \
    || fail "could not record the baseline migration"
fi
APPLIED=$(applied_migrations)
SHIPPED=$(image_migrations bill-app-api:latest)
PENDING=$(comm -13 <(echo "$APPLIED") <(echo "$SHIPPED") | grep . || true)
if [ -z "$PENDING" ]; then
  echo "No new migrations."
else
  echo "New migrations:"; echo "$PENDING" | sed 's/^/    /'
  MIGDIR=$(mktemp -d)
  trap 'rm -rf "$MIGDIR"' EXIT
  docker run --rm --entrypoint sh bill-app-api:latest -c 'tar -C prisma -cf - migrations' | tar -C "$MIGDIR" -xf -
  # shellcheck disable=SC2086
  "$HERE/check-migrations.sh" scan "$MIGDIR/migrations" $PENDING \
    || fail "a new migration is not additive and has not been reviewed (see above). Nothing was changed.
Make it additive, or add it to deploy/migration-policy.txt as 'reviewed' or 'barrier' after review."
fi
# shellcheck disable=SC2086
NEW_BARRIERS=$([ -n "$PENDING" ] && "$HERE/check-migrations.sh" barriers $PENDING || true)
if [ -n "$NEW_BARRIERS" ]; then
  echo "Note: after this deploy the API cannot be rolled back to the current image (barrier: $(echo $NEW_BARRIERS))."
fi

step "5/7 Running database migrations"
if ! docker compose --profile migrate run --rm migrate; then
  fail "a database migration failed. The old API is still running and was not touched.
Check 'docker compose --profile migrate run --rm migrate npx prisma migrate status'.
Database backup from just before: $BACKUP"
fi

step "6/7 Restarting the API"
docker compose up -d --no-deps api || fail "could not start the new API"

step "7/7 Waiting until the API is ready (database reachable and migrated)"
if wait_ready; then
  echo "Ready. Deploy finished. Rollback image: $ROLLBACK_TAG  Backup: $BACKUP"
  record "ok rollback=$ROLLBACK_TAG backup=$BACKUP migrations=$(echo $PENDING | tr ' ' ',')${NEW_BARRIERS:+ barrier=$(echo $NEW_BARRIERS | tr ' ' ',')}"
  exit 0
fi

echo "Not ready after 150 s. Last API log lines:" >&2
docker logs --tail 30 billket-api 2>&1 | sed 's/^/    /' >&2 || true
if [ -n "$NEW_BARRIERS" ]; then
  fail "new API is not ready and was NOT rolled back: migration $(echo $NEW_BARRIERS) makes the previous
server misread data (e.g. a 0.25% GST rate as 0%). Phones keep working offline and sync later.
Fix forward and deploy again. Only if that is impossible: restore $BACKUP (this loses changes saved since $STAMP)."
fi
echo "Rolling back to $ROLLBACK_TAG (its database changes are additive, so it reads the data correctly)" >&2
docker tag "$ROLLBACK_TAG" bill-app-api:latest
docker compose up -d --no-deps api
if wait_ready; then
  fail "new API was not ready; rolled back to $ROLLBACK_TAG, which is running and ready. Backup: $BACKUP"
fi
fail "new API was not ready, and the rolled-back API is not ready either. Check 'docker logs billket-api'.
Backup: $BACKUP"
