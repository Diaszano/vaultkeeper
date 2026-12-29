#!/usr/bin/env bash
set -euo pipefail

die() { echo "ERROR: $*" >&2; exit 1; }

for v in R2_BUCKET R2_ENDPOINT R2_ACCESS_KEY_ID R2_SECRET_ACCESS_KEY BACKUP_PASSWORD; do
  [ -n "${!v:-}" ] || die "missing required variable: $v"
done

# Encrypted and plain replica files cannot share a path.
if [ -n "${LITESTREAM_SSE_KEY:-}" ] && [ -z "${LITESTREAM_PATH:-}" ]; then
  die "LITESTREAM_SSE_KEY needs LITESTREAM_PATH set to a new path, such as litestream-enc"
fi

# Without the volume, attachments and keys would be lost on every deploy.
if [ -n "${RAILWAY_ENVIRONMENT_ID:-}" ] && [ "${RAILWAY_VOLUME_MOUNT_PATH:-}" != /data ]; then
  die "mount a Railway volume at /data"
fi

# Fixed: Litestream only replicates this file, and only in WAL mode.
export DATA_FOLDER=/data DATABASE_URL=sqlite:///data/db.sqlite3 ENABLE_DB_WAL=true
# Fixed: the file backup only covers these paths.
export CONFIG_FILE=/data/config.json RSA_KEY_FILENAME=/data/rsa_key
export ATTACHMENTS_FOLDER=/data/attachments SENDS_FOLDER=/data/sends
# Vaultwarden panics when a variable and its _FILE version are both set.
unset {DATA_FOLDER,DATABASE_URL,ENABLE_DB_WAL,CONFIG_FILE,RSA_KEY_FILENAME,ATTACHMENTS_FOLDER,SENDS_FOLDER}_FILE
export ROCKET_PORT="${PORT:-${ROCKET_PORT:-80}}"

# Litestream rejects its whole config on a bad URL, and monitoring must not stop the vault.
if [ -n "${LITESTREAM_HEARTBEAT_URL:-}" ] && ! [[ "$LITESTREAM_HEARTBEAT_URL" =~ ^https?:// ]]; then
  echo "WARNING: ignoring LITESTREAM_HEARTBEAT_URL: it must start with http:// or https://" >&2
  unset LITESTREAM_HEARTBEAT_URL
fi

db=/data/db.sqlite3
# RESTORE_TIMESTAMP applies once per value, even with a database on the volume.
applied=/data/.restored-at
pending="${RESTORE_TIMESTAMP:-}"
if [ -e "$applied" ] && [ "$(cat "$applied")" = "$pending" ]; then pending=; fi
# The file history is compared by name, in UTC: offsets are refused.
if [ -n "$pending" ] && ! [[ "$pending" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?Z$ ]]; then
  die "RESTORE_TIMESTAMP must be in UTC and end in Z, like 2026-01-31T12:00:00Z"
fi

if [ ! -e "$db" ] || [ -n "$pending" ]; then
  rm -rf "$db".restoring* /data/.db.sqlite3-litestream

  args=(-integrity-check full)
  if [ -n "$pending" ]; then
    args+=(-timestamp "$pending")
  elif [ "${ALLOW_EMPTY_DB:-false}" = true ]; then
    # Without this option an empty replica is an error: never create an empty database by mistake.
    args+=(-if-replica-exists)
  fi

  echo "restoring from R2..."
  litestream restore "${args[@]}" -o "$db.restoring" "$db"
  RESTORE_TIMESTAMP="$pending" files-backup.sh restore

  # The current database is only touched after the restore succeeded. An orphan WAL
  # would corrupt the restored one, so it moves along.
  old="$db.before-restore-$(date -u +%Y%m%dT%H%M%SZ)"
  for suffix in "" -wal -shm; do
    if [ -e "$db$suffix" ]; then mv "$db$suffix" "$old$suffix"; fi
  done
  # The database goes in last: it marks that the restore finished.
  if [ -e "$db.restoring" ]; then mv "$db.restoring" "$db"; fi
  if [ -n "$pending" ]; then printf %s "$pending" > "$applied"; fi
fi

# config.json wins over the environment. Checked here because the restore may bring it back.
if [ -e "$CONFIG_FILE" ]; then
  fixed='"(data_folder|database_url|enable_db_wal|rsa_key_filename|attachments_folder|sends_folder)":[^n]'
  if grep -qE "$fixed" <<<"$(tr -d '[:space:]' < "$CONFIG_FILE")"; then
    die "remove data_folder, database_url, enable_db_wal, rsa_key_filename, attachments_folder and sends_folder from $CONFIG_FILE: they are fixed by the container"
  fi
fi

# Litestream's local state belongs to one replica path: with another one it uploads nothing.
# Dropping it makes Litestream send a full copy. A key without a marker means the path just changed.
marker=/data/.replica-path
replica="${LITESTREAM_PATH:-litestream}"
previous="$replica"
if [ -n "${LITESTREAM_SSE_KEY:-}" ]; then previous=litestream; fi
if [ -e "$marker" ]; then previous="$(cat "$marker")"; fi
if [ "$replica" != "$previous" ]; then rm -rf /data/.db.sqlite3-litestream; fi
printf %s "$replica" > "$marker"

files-backup.sh loop &
exec litestream replicate -exec /start.sh
