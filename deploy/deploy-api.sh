#!/usr/bin/env bash
# Deploys the API server. Each step must succeed or the deploy stops:
#   1. back up the database (and check the file is readable)
#   2. keep the running image as a rollback tag
#   3. build the new images
#   4. run database migrations (prisma migrate deploy) as a separate step;
#      if a migration fails, STOP: the old API keeps running untouched
#   5. restart only the API container
#   6. wait for /health; if it never gets healthy, roll back the image
# Run from the repository root on the server: sudo -E deploy/deploy-api.sh
set -euo pipefail

STAMP=$(date -u +%Y%m%dT%H%M%SZ)
BACKUP_DIR=/home/ubuntu/db-backups
BACKUP="$BACKUP_DIR/pre-deploy-$STAMP.dump"

step() { echo; echo "==> $*"; }
fail() { echo "DEPLOY STOPPED: $*" >&2; exit 1; }

step "1/6 Backing up the database to $BACKUP"
mkdir -p "$BACKUP_DIR"
docker exec billket-postgres sh -c 'pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" -Fc' > "$BACKUP" \
  || fail "database backup failed"
test -s "$BACKUP" || fail "backup file is empty"
docker exec -i billket-postgres pg_restore -l < "$BACKUP" > /dev/null || fail "backup file is not readable"

step "2/6 Keeping the running API image as bill-app-api:rollback-$STAMP"
docker tag bill-app-api:latest "bill-app-api:rollback-$STAMP" || fail "could not tag the rollback image"

step "3/6 Building the new API and migration images"
docker compose build api || fail "API image build failed"
docker compose --profile migrate build migrate || fail "migration image build failed"

step "4/6 Running database migrations"
# One time only: the live database existed before Prisma migrations were used.
# Its structure was checked to equal migration 0_init, so 0_init is recorded as
# already applied instead of being run (running it would fail: tables exist).
HAS_HISTORY=$(docker exec billket-postgres sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -tAc "select to_regclass('"'"'public._prisma_migrations'"'"') is not null"')
HAS_TABLES=$(docker exec billket-postgres sh -c 'psql -U "$POSTGRES_USER" -d "$POSTGRES_DB" -tAc "select to_regclass('"'"'public.\"User\"'"'"') is not null"')
if [ "$HAS_HISTORY" = "f" ] && [ "$HAS_TABLES" = "t" ]; then
  echo "Existing database without migration history: recording baseline 0_init"
  docker compose --profile migrate run --rm migrate npx prisma migrate resolve --applied 0_init \
    || fail "could not record the baseline migration"
fi
if ! docker compose --profile migrate run --rm migrate; then
  fail "a database migration failed. The old API is still running and was not touched.
Check 'docker compose --profile migrate run --rm migrate npx prisma migrate status'.
Database backup from just before: $BACKUP"
fi

step "5/6 Restarting the API"
docker compose up -d --no-deps api || fail "could not start the new API"

step "6/6 Waiting for /health"
for _ in $(seq 1 30); do
  if curl -fsS http://localhost:4000/health > /dev/null; then
    echo "Healthy. Deploy finished. Rollback image: bill-app-api:rollback-$STAMP  Backup: $BACKUP"
    exit 0
  fi
  sleep 5
done
echo "Not healthy after 150 s - rolling back to bill-app-api:rollback-$STAMP" >&2
docker tag "bill-app-api:rollback-$STAMP" bill-app-api:latest
docker compose up -d --no-deps api
fail "new API was not healthy; rolled back. (Migrations already applied are additive; backup: $BACKUP)"
