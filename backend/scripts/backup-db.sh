#!/usr/bin/env bash
set -Eeuo pipefail
umask 077

BACKUP_DIR="${BACKUP_DIR:-/home/ubuntu/backups}"
CONTAINER_NAME="${CONTAINER_NAME:-billket-postgres}"
DB_USER="${DB_USER:-billket_user}"
DB_NAME="${DB_NAME:-billket_db}"
# Backups are ~150 KB each; keep a full year locally (about 55 MB).
RETENTION_DAYS="${RETENTION_DAYS:-365}"

if ! [[ "$RETENTION_DAYS" =~ ^[1-9][0-9]*$ ]]; then
  echo "ERROR: RETENTION_DAYS must be a positive integer." >&2
  exit 1
fi

mkdir -p "$BACKUP_DIR"
chmod 700 "$BACKUP_DIR"

exec 9>"$BACKUP_DIR/.backup.lock"
if ! flock -n 9; then
  echo "Another backup is already running. Exiting."
  exit 1
fi

TIMESTAMP=$(date -u +"%Y%m%dT%H%M%SZ")
BACKUP_FILE="$BACKUP_DIR/billket_db_${TIMESTAMP}.dump"
CHECKSUM_FILE="${BACKUP_FILE}.sha256"
TEMP_FILE="${BACKUP_FILE}.partial"
TEMP_CHECKSUM="${CHECKSUM_FILE}.partial"

cleanup() {
  rm -f -- "$TEMP_FILE" "$TEMP_CHECKSUM"
}
trap cleanup EXIT

echo "[$(date -u)] Starting PostgreSQL backup..."

if [[ "$(docker inspect -f '{{.State.Running}}' "$CONTAINER_NAME" 2>/dev/null || true)" != "true" ]]; then
  echo "ERROR: PostgreSQL container is not running." >&2
  exit 1
fi

if [[ "$(docker inspect -f '{{.State.Health.Status}}' "$CONTAINER_NAME" 2>/dev/null || true)" != "healthy" ]]; then
  echo "ERROR: PostgreSQL container is not healthy. Backup aborted." >&2
  exit 1
fi

docker exec "$CONTAINER_NAME" pg_dump \
  -U "$DB_USER" \
  -d "$DB_NAME" \
  -Fc > "$TEMP_FILE"

if [[ ! -s "$TEMP_FILE" ]]; then
  echo "ERROR: Backup file is empty." >&2
  exit 1
fi

echo "Verifying backup archive..."
docker exec -i "$CONTAINER_NAME" pg_restore --list < "$TEMP_FILE" > /dev/null

CHECKSUM=$(sha256sum "$TEMP_FILE")
CHECKSUM=${CHECKSUM%% *}

printf '%s  %s\n' "$CHECKSUM" "$(basename "$BACKUP_FILE")" > "$TEMP_CHECKSUM"

chmod 600 "$TEMP_FILE" "$TEMP_CHECKSUM"
mv -- "$TEMP_FILE" "$BACKUP_FILE"
mv -- "$TEMP_CHECKSUM" "$CHECKSUM_FILE"

echo "BACKUP VERIFIED"
ls -lh "$BACKUP_FILE" "$CHECKSUM_FILE"
echo "SHA256: $CHECKSUM"

# Optional off-site copy (protects against losing the EC2 disk).
# Set BACKUP_S3_URI, e.g. s3://my-bucket/billket-db/, in the systemd unit.
# The local backup is always kept; an upload failure is reported, not hidden.
OFFSITE_FAILED=0
if [[ -n "${BACKUP_S3_URI:-}" ]]; then
  echo "Copying backup off-site to ${BACKUP_S3_URI}..."
  if aws s3 cp "$BACKUP_FILE" "${BACKUP_S3_URI%/}/$(basename "$BACKUP_FILE")" --sse AES256 --only-show-errors \
    && aws s3 cp "$CHECKSUM_FILE" "${BACKUP_S3_URI%/}/$(basename "$CHECKSUM_FILE")" --sse AES256 --only-show-errors; then
    echo "OFF-SITE COPY OK"
  else
    echo "ERROR: off-site copy failed; local backup is kept at $BACKUP_FILE" >&2
    OFFSITE_FAILED=1
  fi
else
  echo "WARNING: BACKUP_S3_URI not set; backup exists only on this server."
fi

echo "Removing backups older than $RETENTION_DAYS days..."
while IFS= read -r -d '' OLD_FILE; do
  rm -f -- "$OLD_FILE" "${OLD_FILE%.dump}.dump.sha256"
done < <(
  find "$BACKUP_DIR" -maxdepth 1 -type f \
    -name 'billket_db_*.dump' \
    -mtime "+$RETENTION_DAYS" -print0
)

echo "[$(date -u)] Backup completed successfully."

if [[ "$OFFSITE_FAILED" -ne 0 ]]; then
  exit 2
fi
