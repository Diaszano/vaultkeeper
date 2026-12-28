#!/usr/bin/env bash
# Constrói a imagem e testa /alive, backup e restauração contra um S3 local.
set -euo pipefail
cd "$(dirname "$0")/.."

image=vw-smoke
id="vw-smoke-$$"
s3_image="$(awk '/AS rclone/ {print $2}' Dockerfile)"
jar="$(mktemp)"
url=

cleanup() {
  rc=$?
  if [ "$rc" -ne 0 ]; then docker logs "$id-app" 2>&1 | tail -n 60 || true; fi
  docker rm -f "$id-app" "$id-s3" >/dev/null 2>&1 || true
  docker volume rm "$id-data" >/dev/null 2>&1 || true
  docker network rm "$id" >/dev/null 2>&1 || true
  rm -f "$jar"
}
trap cleanup EXIT

fail() { echo "FALHOU: $*" >&2; exit 1; }

# start [VAR=valor ...]: sobe a aplicação no volume atual.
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
  fail "/alive não respondeu"
}

invite() { curl -fsS -b "$jar" -H 'Content-Type: application/json' -d "{\"email\":\"$1\"}" "$url/admin/invite" >/dev/null; }
has_user() { local users; users="$(curl -fsS -b "$jar" "$url/admin/users")" || fail "/admin/users"; grep -qF "$1" <<<"$users"; }
key_hash() { docker exec "$id-app" sha256sum /data/rsa_key.pem; }

wipe() {
  docker rm -f "$id-app" >/dev/null
  docker volume rm "$id-data" >/dev/null
}

# O container deve parar com erro e sem deixar um banco no volume.
must_refuse() {
  local why="$1"; shift
  start "$@"
  local code
  code="$(timeout_wait)"
  [ "$code" != 0 ] || fail "$why: saiu com código 0"
  docker run --rm -v "$id-data:/data" --entrypoint sh "$image" -c '! test -e /data/db.sqlite3' \
    || fail "$why: criou um banco"
  wipe
  echo "ok: recusa iniciar ($why)"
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

# Encerramento limpo: o Litestream envia o que falta.
stop() { docker stop -t 30 "$id-app" >/dev/null; }

docker build -t "$image" .
docker network create "$id" >/dev/null
docker run -d --name "$id-s3" --network "$id" --network-alias s3 --entrypoint sh "$s3_image" \
  -c 'mkdir -p /srv/vw && exec rclone serve s3 --auth-key testkey,testsecret --addr :8080 /srv' >/dev/null
sleep 2

must_refuse "réplica vazia"
must_refuse "credencial errada" ALLOW_EMPTY_DB=true R2_SECRET_ACCESS_KEY=errada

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

must_refuse "senha de backup errada" BACKUP_PASSWORD=outra

start
wait_alive
has_user antes@example.com || fail "usuário não restaurado"
has_user depois@example.com || fail "última escrita não restaurada"
[ "$(docker exec "$id-app" cat /data/attachments/x/f)" = anexo ] || fail "anexo não restaurado"
[ "$(key_hash)" = "$original_key" ] || fail "chave RSA não restaurada"
echo "ok: backup e restauração"
stop

# Restauração que falha não pode tocar no banco que está no volume.
start RESTORE_TIMESTAMP=2000-01-01T00:00:00Z
[ "$(timeout_wait)" != 0 ] || fail "ponto inexistente: saiu com código 0"
docker run --rm -v "$id-data:/data" --entrypoint sh "$image" -c 'test -s /data/db.sqlite3' \
  || fail "restauração falha apagou o banco"
echo "ok: restauração falha preserva o banco"

# Voltar no tempo com o banco ainda no volume.
start "RESTORE_TIMESTAMP=$cutoff"
wait_alive
has_user antes@example.com || fail "ponto no tempo perdeu dados"
if has_user depois@example.com; then fail "ponto no tempo ignorado"; fi
invite rollback@example.com
stop

# A mesma variável não restaura de novo.
start "RESTORE_TIMESTAMP=$cutoff"
wait_alive
has_user rollback@example.com || fail "RESTORE_TIMESTAMP aplicado duas vezes"
stop
wipe

start
wait_alive
has_user rollback@example.com || fail "escrita após o rollback perdida"
if has_user depois@example.com; then fail "estado descartado voltou"; fi
echo "ok: rollback"

# Com banco no volume, o R2 não é usado para restaurar.
stop
start
wait_alive
if grep -q "restaurando do R2" <<<"$(docker logs "$id-app" 2>&1)"; then fail "restaurou por cima do volume"; fi
echo "TUDO OK"
