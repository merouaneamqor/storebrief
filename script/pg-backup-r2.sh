#!/bin/sh
# Nightly Postgres backup to Cloudflare R2, run by the Kamal "backup" accessory
# (image postgres:17-alpine, see config/deploy.yml).
#
#   sh pg-backup-r2        wait for BACKUP_HOUR_UTC every day, back up, prune
#   sh pg-backup-r2 now    one backup + prune, then exit (kamal backup)
#
# Env: PGHOST PGUSER PGPASSWORD PGDATABASE (read by pg_dump),
#      R2_ACCOUNT_ID R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY R2_BACKUP_BUCKET,
#      BACKUP_HOUR_UTC (default 2), BACKUP_KEEP_DAYS (default 14),
#      BACKUP_PREFIX (default postgres).
set -eu

: "${PGDATABASE:?set PGDATABASE}"
: "${R2_ACCOUNT_ID:?set R2_ACCOUNT_ID}"
: "${R2_ACCESS_KEY_ID:?set R2_ACCESS_KEY_ID}"
: "${R2_SECRET_ACCESS_KEY:?set R2_SECRET_ACCESS_KEY}"
: "${R2_BACKUP_BUCKET:?set R2_BACKUP_BUCKET}"
BACKUP_HOUR_UTC="${BACKUP_HOUR_UTC:-2}"
BACKUP_KEEP_DAYS="${BACKUP_KEEP_DAYS:-14}"
BACKUP_PREFIX="${BACKUP_PREFIX:-postgres}"

log() { echo "[pg-backup-r2] $(date -u +%Y-%m-%dT%H:%M:%SZ) $*"; }

# rclone talks to R2 through its S3 API. Configured from env only: no file.
if ! command -v rclone >/dev/null 2>&1; then
  log "installing rclone"
  apk add --no-cache rclone >/dev/null
fi
export RCLONE_CONFIG_R2_TYPE=s3
export RCLONE_CONFIG_R2_PROVIDER=Cloudflare
export RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID"
export RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"
export RCLONE_CONFIG_R2_ENDPOINT="https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com"
export RCLONE_CONFIG_R2_REGION=auto
export RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true
remote="r2:${R2_BACKUP_BUCKET}/${BACKUP_PREFIX}"

backup() {
  name="${PGDATABASE}-$(date -u +%Y%m%dT%H%M%SZ).dump"
  file="/tmp/${name}"
  log "dumping ${PGDATABASE}"
  if ! pg_dump --format=custom --no-owner --file="$file"; then
    rm -f "$file"
    log "pg_dump failed"
    return 1
  fi
  log "uploading ${name} ($(wc -c < "$file") bytes)"
  if ! rclone copyto "$file" "${remote}/${name}"; then
    rm -f "$file"
    log "upload failed"
    return 1
  fi
  rm -f "$file"
  log "removing backups older than ${BACKUP_KEEP_DAYS} days"
  rclone delete --min-age "${BACKUP_KEEP_DAYS}d" "$remote" || log "prune failed"
  log "done"
}

# Plain arithmetic on the Unix clock (UTC days are 86400 s), so it does not
# depend on which `date -d` formats the image's date supports.
seconds_until_next_run() {
  now=$(date -u +%s)
  wait=$(( (BACKUP_HOUR_UTC * 3600 - now % 86400 + 86400) % 86400 ))
  [ "$wait" -eq 0 ] && wait=86400
  echo "$wait"
}

if [ "${1:-}" = "now" ]; then
  backup
  exit $?
fi

log "nightly backup at $(printf '%02d' "$BACKUP_HOUR_UTC"):00 UTC, keeping ${BACKUP_KEEP_DAYS} days"
while true; do
  wait=$(seconds_until_next_run)
  log "next backup in ${wait}s"
  sleep "$wait"
  backup || log "backup failed, retrying tomorrow"
done
