#!/usr/bin/env bash
# Builds the image and tests /alive, backup and restore against a local S3.
set -euo pipefail
cd "$(dirname "$0")/.."
tests/templates.sh

image=vw-smoke
id="vw-smoke-$$"
s3_image="$(awk '/AS rclone/ {print $2}' Dockerfile)"
jar="$(mktemp)"
url=

cleanup() {
  rc=$?
  if [ "$rc" -ne 0 ]; then docker logs "$id-app" 2>&1 | tail -n 60 || true; fi
  docker rm -f "$id-app" "$id-s3" "$id-hb" >/dev/null 2>&1 || true
  docker volume rm "$id-data" >/dev/null 2>&1 || true
  docker network rm "$id" >/dev/null 2>&1 || true
  rm -f "$jar"
}
trap cleanup EXIT

fail() { echo "FAILED: $*" >&2; exit 1; }

# start [VAR=value ...]: starts the application on the current volume.
start() {
  local extra=() v
  for v in "$@"; do extra+=(-e "$v"); done
  docker rm -f "$id-app" >/dev/null 2>&1 || true
  docker run -d --name "$id-app" --network "$id" -v "$id-data:/data" -p 127.0.0.1::80 \
    -e R2_BUCKET=vw -e R2_ENDPOINT=http://s3:8080 \
    -e R2_ACCESS_KEY_ID=testkey -e R2_SECRET_ACCESS_KEY=testsecret \
    -e BACKUP_PASSWORD=senha-de-teste -e ADMIN_TOKEN=token-de-teste \
    -e BACKUP_INITIAL_DELAY=1h ${extra[@]+"${extra[@]}"} "$image" >/dev/null
}

wait_alive() {
  url="http://$(docker port "$id-app" 80/tcp | head -n1)"
  for _ in $(seq 60); do
    if curl -fs "$url/alive" >/dev/null 2>&1; then
      rm -f "$jar"
      curl -fsS -c "$jar" -o /dev/null --data-urlencode token=token-de-teste "$url/admin"
      return
    fi
    sleep 1
  done
  fail "/alive did not answer"
}

invite() { curl -fsS -b "$jar" -H 'Content-Type: application/json' -d "{\"email\":\"$1\"}" "$url/admin/invite" >/dev/null; }
has_user() { local users; users="$(curl -fsS -b "$jar" "$url/admin/users")" || fail "/admin/users"; grep -qF "$1" <<<"$users"; }
key_hash() { docker exec "$id-app" sha256sum /data/rsa_key.pem; }

wipe() {
  docker rm -f "$id-app" >/dev/null
  docker volume rm "$id-data" >/dev/null
}

# The container must exit with an error and leave no database on the volume.
must_refuse() {
  local why="$1"; shift
  start "$@"
  local code
  code="$(timeout_wait)"
  [ "$code" != 0 ] || fail "$why: exit code 0"
  docker run --rm -v "$id-data:/data" --entrypoint sh "$image" -c '! test -e /data/db.sqlite3' \
    || fail "$why: created a database"
  wipe
  echo "ok: refuses to start ($why)"
}

timeout_wait() {
  for _ in $(seq 60); do
    if [ "$(docker inspect -f '{{.State.Running}}' "$id-app")" = false ]; then
      docker inspect -f '{{.State.ExitCode}}' "$id-app"
      return
    fi
    sleep 1
  done
  echo 0
}

# Clean shutdown: Litestream ships what is left.
stop() { docker stop -t 30 "$id-app" >/dev/null; }

docker build -t "$image" .
docker network create "$id" >/dev/null
docker run -d --name "$id-s3" --network "$id" --network-alias s3 --entrypoint sh "$s3_image" \
  -c 'mkdir -p /srv/vw /srv/empty && exec rclone serve s3 --auth-key testkey,testsecret --addr :8080 /srv' >/dev/null
sleep 2

must_refuse "empty replica"
must_refuse "wrong credentials" ALLOW_EMPTY_DB=true R2_SECRET_ACCESS_KEY=errada

start ALLOW_EMPTY_DB=true
wait_alive
echo "ok: /alive"

# The image healthcheck must follow PORT, as the entrypoint does.
stop
start PORT=8080
check="$(docker inspect -f '{{index .Config.Healthcheck.Test 1}}' "$image")"
for i in $(seq 60); do
  if docker exec "$id-app" sh -c "$check" >/dev/null 2>&1; then break; fi
  [ "$i" -lt 60 ] || fail "healthcheck with PORT=8080"
  sleep 1
done
echo "ok: healthcheck with PORT=8080"
stop

# A broken template stops Vaultwarden at startup, so boot once with them on.
start TEMPLATES_FOLDER=/usr/local/share/vaultkeeper/templates
wait_alive
css="$(curl -fsS "$url/css/vaultwarden.css")" || fail "templates: no CSS"
grep -qF '239 241 245' <<<"$css" || fail "templates: theme not applied"
echo "ok: templates load"
stop
start
wait_alive
invite antes@example.com
docker exec "$id-app" sh -c 'mkdir -p /data/attachments/x && echo anexo > /data/attachments/x/f'
original_key="$(key_hash)"
docker exec "$id-app" files-backup.sh backup
sleep 3
cutoff="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
sleep 3
invite depois@example.com
stop
wipe

must_refuse "wrong backup password" BACKUP_PASSWORD=outra

start
wait_alive
has_user antes@example.com || fail "user not restored"
has_user depois@example.com || fail "last write not restored"
[ "$(docker exec "$id-app" cat /data/attachments/x/f)" = anexo ] || fail "attachment not restored"
[ "$(key_hash)" = "$original_key" ] || fail "RSA key not restored"
echo "ok: backup and restore"
stop

# A failed restore must not touch the database on the volume.
start RESTORE_TIMESTAMP=2000-01-01T00:00:00Z
[ "$(timeout_wait)" != 0 ] || fail "missing point in time: exit code 0"
docker run --rm -v "$id-data:/data" --entrypoint sh "$image" -c 'test -s /data/db.sqlite3' \
  || fail "failed restore deleted the database"
echo "ok: a failed restore keeps the database"

# Go back in time with the database still on the volume.
start "RESTORE_TIMESTAMP=$cutoff"
wait_alive
has_user antes@example.com || fail "point in time lost data"
if has_user depois@example.com; then fail "point in time ignored"; fi
invite rollback@example.com
stop

# The same variable does not restore again.
start "RESTORE_TIMESTAMP=$cutoff"
wait_alive
has_user rollback@example.com || fail "RESTORE_TIMESTAMP applied twice"
stop
wipe

start
wait_alive
has_user rollback@example.com || fail "write after the rollback lost"
if has_user depois@example.com; then fail "discarded state came back"; fi
echo "ok: rollback"

# With a database on the volume, R2 is not used to restore.
stop
start
wait_alive
if grep -q "restoring from R2" <<<"$(docker logs "$id-app" 2>&1)"; then fail "restored over the volume"; fi

# The database and the backed-up paths cannot be moved.
stop
start DATABASE_URL=sqlite:///tmp/other.sqlite3 DATABASE_URL_FILE=/tmp/missing DATA_FOLDER=/tmp/d ENABLE_DB_WAL=false \
  CONFIG_FILE=/tmp/config.json RSA_KEY_FILENAME=/tmp/key ATTACHMENTS_FOLDER=/tmp/a SENDS_FOLDER=/tmp/s
wait_alive
has_user rollback@example.com || fail "environment replaced the database"
docker exec "$id-app" sh -c 'for f in other.sqlite3 d key.pem a s; do ! test -e "/tmp/$f" || exit 1; done' \
  || fail "environment moved a fixed path"
echo "ok: fixed variables ignore the environment"
# The admin panel saves config.json, which must keep working.
docker exec "$id-app" sh -c 'echo "{\"invitation_org_name\": \"Vault\", \"database_url\": null}" > /data/config.json'
stop
start
wait_alive
docker exec "$id-app" sh -c 'echo "{\"database_url\": \"sqlite:///tmp/other.sqlite3\"}" > /data/config.json'
stop
start
[ "$(timeout_wait)" != 0 ] || fail "database_url in config.json: exit code 0"
grep -q "fixed by the container" <<<"$(docker logs "$id-app" 2>&1)" || fail "database_url in config.json: no message"
docker run --rm -v "$id-data:/data" --entrypoint rm "$image" /data/config.json
echo "ok: refuses a database_url in config.json"

# --- Incremental attachment mirror and heartbeats ---

# rclone on the S3 test server, with the same crypt remotes as files-backup.sh.
remote() {
  docker run --rm --network "$id" --entrypoint sh "$s3_image" -c '
    export RCLONE_CONFIG=/dev/null RCLONE_CONFIG_R2_TYPE=s3 RCLONE_CONFIG_R2_PROVIDER=Cloudflare
    export RCLONE_CONFIG_R2_ENDPOINT=http://s3:8080 RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true
    export RCLONE_CONFIG_R2_ACCESS_KEY_ID=testkey RCLONE_CONFIG_R2_SECRET_ACCESS_KEY=testsecret
    pw="$(printf %s senha-de-teste | rclone obscure -)"
    export RCLONE_CONFIG_CRYPT_TYPE=crypt RCLONE_CONFIG_CRYPT_REMOTE=r2:vw/files RCLONE_CONFIG_CRYPT_PASSWORD="$pw"
    export RCLONE_CONFIG_MIRROR_TYPE=crypt RCLONE_CONFIG_MIRROR_REMOTE=r2:vw/attachments RCLONE_CONFIG_MIRROR_PASSWORD="$pw"
    exec rclone "$@"' sh "$@"
}
app() { docker exec "$id-app" sh -c "$1"; }
backup() { docker exec "$@" "$id-app" files-backup.sh backup; }
# Name, inode and change time of every stored mirror object: any upload changes it.
stored() { docker exec "$id-s3" sh -c 'find /srv/vw/attachments/*/ -type f -exec stat -c "%n %i %Z" {} + 2>/dev/null | sort' || true; }
objects() { docker exec "$id-s3" sh -c 'find /srv/vw -type f ! -path "*/litestream/*" | sort'; }
current() { remote lsf -R --files-only mirror:current/attachments; }
history_files() { remote lsf -R --files-only mirror:history; }
count() { grep -c . <<<"$1" || true; }
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }
pings() { local logs; logs="$(docker logs "$id-hb" 2>&1)"; grep -c "GET $1 " <<<"$logs" || true; }
file='/data/attachments/x/a b é.txt'

# Logs the request line before answering, so no ping goes unrecorded.
# shellcheck disable=SC2016
docker run -d --name "$id-hb" --network "$id" --network-alias hb --entrypoint sh "$s3_image" -c '
  cat > /h <<"EOF"
#!/bin/sh
read -r line; echo "$line" > /proc/1/fd/1
cr="$(printf "\r")"
while read -r header && [ "$header" != "$cr" ]; do :; done
printf "HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
EOF
  chmod +x /h && exec nc -lk -p 8000 -e /h' >/dev/null

stop
start BACKUP_HEARTBEAT_URL=http://hb:8000/backup LITESTREAM_HEARTBEAT_URL=http://hb:8000/litestream
wait_alive
app "echo acento > '$file' && mkdir -p /data/sends/s && echo envio > '/data/sends/s/é f'"
backup
before="$(stored)"
[ -n "$before" ] || fail "no attachment mirror"
sleep 2
backup
[ "$(stored)" = "$before" ] || fail "unchanged attachments were uploaded again"
echo "ok: unchanged attachments are not uploaded again"
[ "$(pings /backup)" = 2 ] || fail "backup heartbeat not received"
backup -e BACKUP_HEARTBEAT_URL=http://127.0.0.1:1/ || fail "unreachable heartbeat failed the backup"
for i in $(seq 60); do
  [ "$(pings /litestream)" = 0 ] || break
  [ "$i" -lt 60 ] || fail "litestream heartbeat not received"
  sleep 1
done
echo "ok: heartbeats"

# Deleted attachments move to history.
sleep 2
present="$(now)"
sleep 3
app "rm '$file'"
backup
grep -q 'attachments/x/a b é.txt$' <<<"$(history_files)" || fail "deleted attachment not in history"
if grep -q 'a b é' <<<"$(current)"; then fail "deleted attachment still in current"; fi
stop
wipe

start
wait_alive
app "! test -e '$file'" || fail "plain restore brought a deleted attachment back"
[ "$(app 'cat /data/attachments/x/f')" = anexo ] || fail "mirrored attachment not restored"
[ "$(app "cat '/data/sends/s/é f'")" = envio ] || fail "send not restored"
stop
wipe

start "RESTORE_TIMESTAMP=${present%Z}.5Z"
wait_alive
[ "$(app "cat '$file'")" = acento ] || fail "point-in-time restore lost a deleted attachment"
echo "ok: deleted attachment returns only on a point-in-time restore"

# restore-history undoes a sync.
run="$(remote lsf --dirs-only mirror:history | tail -n1)"
app "rm '$file'"
docker exec "$id-app" files-backup.sh restore-history "${run%/}"
[ "$(app "cat '$file'")" = acento ] || fail "restore-history"
if docker exec "$id-app" files-backup.sh restore-history 20000101T000000Z; then fail "restore-history of a missing run succeeded"; fi
echo "ok: restore-history"

# A timestamp with an offset is refused before the database is touched.
stop
start "RESTORE_TIMESTAMP=$(date -u +%Y-%m-%dT%H:%M:%S+00:00)"
[ "$(timeout_wait)" != 0 ] || fail "timestamp with offset: exit code 0"
grep -q "RESTORE_TIMESTAMP must" <<<"$(docker logs "$id-app" 2>&1)" || fail "timestamp with offset: no message"
docker run --rm -v "$id-data:/data" --entrypoint sh "$image" -c \
  'test -s /data/db.sqlite3 && ! ls /data/db.sqlite3.restoring* 2>/dev/null' || fail "timestamp with offset: database touched"
echo "ok: refuses a timestamp with an offset"

start BACKUP_HEARTBEAT_URL=http://hb:8000/backup LITESTREAM_HEARTBEAT_URL=hb:8000/no-scheme
wait_alive
echo "ok: a malformed heartbeat URL does not stop the vault"

# A wrong password must not start a second backup set.
before="$(objects)"
if backup -e BACKUP_PASSWORD=other; then fail "backup accepted a wrong password"; fi
[ "$(objects)" = "$before" ] || fail "wrong password changed the bucket"
echo "ok: backup refuses a wrong password"

# Mass-loss guard: more than 5 mirrored files and an empty directory.
# Expanded inside the container.
# shellcheck disable=SC2016
app 'for i in 1 2 3 4 5 6; do echo $i > /data/attachments/x/f$i; done; rm -f /data/attachments/x/f "/data/attachments/x/a b é.txt"'
backup
[ "$(count "$(current)")" = 6 ] || fail "expected 6 mirrored attachments"
app 'rm /data/attachments/x/*'
sent="$(pings /backup)"
if backup; then fail "mass-loss guard did not fail"; fi
[ "$(count "$(current)")" = 6 ] || fail "mass-loss guard lost the mirror"
[ "$(pings /backup)" = "$sent" ] || fail "mass-loss guard sent a heartbeat"
app 'rm -r /data/attachments'
if backup; then fail "mass-loss guard ignored a missing directory"; fi
[ "$(count "$(current)")" = 6 ] || fail "mass-loss guard lost the mirror"
echo "ok: mass-loss guard"

# Sends expire on their own, so an empty sends/ is never mass loss.
# shellcheck disable=SC2016
app 'mkdir -p /data/attachments/x /data/sends/s && echo 1 > /data/attachments/x/f1 && for i in 1 2 3 4 5 6; do echo $i > /data/sends/s/$i; done'
backup
app 'rm /data/sends/s/*'
backup || fail "expired sends tripped the mass-loss guard"
[ -z "$(remote lsf -R --files-only mirror:current/sends)" ] || fail "expired sends still in current"
echo "ok: expired sends are synced"

# Unsupported retention purges nothing.
before="$(objects)"
runs="$(history_files)"
app 'mkdir -p /data/attachments/x && echo 1 > /data/attachments/x/f1'
if backup -e BACKUP_RETENTION=1h30m; then fail "accepted BACKUP_RETENTION=1h30m"; fi
[ -z "$(comm -23 <(printf '%s\n' "$before" | grep /files/) <(objects))" ] || fail "1h30m deleted a tar"
[ -z "$(comm -23 <(printf '%s\n' "$runs" | sort) <(history_files | sort))" ] || fail "1h30m purged history"
# Up to 5 files, an empty directory is a real deletion.
app 'rm -r /data/attachments'
remote delete mirror:current/attachments --exclude '/x/f[12]'
backup
[ -z "$(current)" ] || fail "emptied directory not synced"
[ -n "$(history_files)" ] || fail "expected history"
sleep 3
backup -e BACKUP_RETENTION=1s
[ -z "$(history_files)" ] || fail "old history not purged"
echo "ok: retention"

# A full tar from an older version still restores.
app 'mkdir -p /tmp/l/attachments/old /tmp/l/sends/old && echo legado > "/tmp/l/attachments/old/a é" && echo legado > /tmp/l/sends/old/f \
  && cp /data/rsa_key.pem /tmp/l/ && tar -czf /tmp/legacy.tar.gz -C /tmp/l attachments sends rsa_key.pem'
docker cp "$id-app:/tmp/legacy.tar.gz" "$jar.tar.gz"
docker run --rm -i --network "$id" --entrypoint sh "$s3_image" -c 'cat > /tmp/t && export RCLONE_CONFIG=/dev/null RCLONE_CONFIG_R2_TYPE=s3 RCLONE_CONFIG_R2_PROVIDER=Cloudflare RCLONE_CONFIG_R2_ENDPOINT=http://s3:8080 RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true RCLONE_CONFIG_R2_ACCESS_KEY_ID=testkey RCLONE_CONFIG_R2_SECRET_ACCESS_KEY=testsecret RCLONE_CONFIG_CRYPT_TYPE=crypt RCLONE_CONFIG_CRYPT_REMOTE=r2:vw/files && RCLONE_CONFIG_CRYPT_PASSWORD="$(printf %s senha-de-teste | rclone obscure -)" rclone copyto /tmp/t crypt:files-29990101T000000Z.tar.gz' < "$jar.tar.gz"
rm -f "$jar.tar.gz"
stop
wipe
start
wait_alive
[ "$(app 'cat "/data/attachments/old/a é"')" = legado ] || fail "legacy tar: attachment not restored"
[ "$(app 'cat /data/sends/old/f')" = legado ] || fail "legacy tar: send not restored"
echo "ok: legacy full tar restores"

# A wrong password aborts startup also when only the mirror exists.
backup
stop
wipe
# Through the S3 API: the test server caches its listings.
remote delete r2:vw/files
must_refuse "wrong password, mirror only" BACKUP_PASSWORD=other
start
wait_alive
[ "$(app 'cat "/data/attachments/old/a é"')" = legado ] || fail "mirror-only restore"
echo "ok: restores from the mirror without a tar"

# An empty volume and bucket still report a heartbeat.
sent="$(pings /backup)"
docker run --rm --network "$id" -e R2_BUCKET=empty -e R2_ENDPOINT=http://s3:8080 -e R2_ACCESS_KEY_ID=testkey \
  -e R2_SECRET_ACCESS_KEY=testsecret -e BACKUP_PASSWORD=senha-de-teste -e BACKUP_HEARTBEAT_URL=http://hb:8000/backup \
  --entrypoint files-backup.sh "$image" backup
[ "$(pings /backup)" = $((sent + 1)) ] || fail "no heartbeat with nothing to back up"
echo "ok: heartbeat with nothing to back up"

# A new replica path on a volume with a database must get a full copy, and so must the way back.
# The test server does not support SSE-C: encryption itself is not covered here.
stop
wipe
must_refuse "encryption key without a new path" "LITESTREAM_SSE_KEY=$(openssl rand -base64 32)"

# move <mail> [VAR=value]: invite on the existing volume, then restore from that path alone.
move() {
  local mail="$1"; shift
  stop
  start "$@"
  wait_alive
  invite "$mail"
  stop
  wipe
  start "$@"
  wait_alive
  has_user "$mail" || fail "replica path change: lost $mail"
}
start
wait_alive
move moved@example.com LITESTREAM_PATH=litestream-2
move back@example.com
has_user moved@example.com || fail "replica path change: lost the data from the second path"
echo "ok: replica path can change and change back"

echo "ALL OK"
