#!/usr/bin/env bash
# Backup do que o Litestream não cobre: anexos, sends, chaves RSA e config.json.
# Uso: files-backup.sh backup | list | restore [arquivo] | restore-history <ts> | loop
# crypt:  keys and config, one tar per backup.
# mirror: current/ holds attachments and sends; history/<ts>/ what the run at <ts> removed or replaced.
set -euo pipefail

export RCLONE_CONFIG=/dev/null
export RCLONE_CONFIG_R2_TYPE=s3 RCLONE_CONFIG_R2_PROVIDER=Cloudflare
export RCLONE_CONFIG_R2_ENDPOINT="$R2_ENDPOINT"
export RCLONE_CONFIG_R2_ACCESS_KEY_ID="$R2_ACCESS_KEY_ID"
export RCLONE_CONFIG_R2_SECRET_ACCESS_KEY="$R2_SECRET_ACCESS_KEY"
# Token restrito a um bucket não pode criar nem consultar buckets.
export RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true
export RCLONE_CONFIG_CRYPT_TYPE=crypt
export RCLONE_CONFIG_CRYPT_REMOTE="r2:$R2_BUCKET/files"
RCLONE_CONFIG_CRYPT_PASSWORD="$(printf %s "$BACKUP_PASSWORD" | rclone obscure -)"
export RCLONE_CONFIG_CRYPT_PASSWORD
export RCLONE_CONFIG_MIRROR_TYPE=crypt
# Outside files/: older images run a recursive delete there.
export RCLONE_CONFIG_MIRROR_REMOTE="r2:$R2_BUCKET/attachments"
export RCLONE_CONFIG_MIRROR_PASSWORD="$RCLONE_CONFIG_CRYPT_PASSWORD"

data=/data

list() { rclone lsf crypt: --files-only | sort; }

# Com a senha errada o rclone esconde os arquivos em vez de falhar.
# The expected names are required: a wrong key can decrypt a stray name into garbage.
check_password() {
  local raw seen
  raw="$(rclone lsf "r2:$R2_BUCKET/files" --files-only)"
  seen="$(list)"
  if [ -n "$raw" ] && ! grep -q '^files-' <<<"$seen"; then wrong_password; fi
  raw="$(rclone lsf -R --files-only "r2:$R2_BUCKET/attachments")"
  seen="$(rclone lsf -R --files-only mirror:)"
  if [ -n "$raw" ] && ! grep -qE '^(current|history)/' <<<"$seen"; then wrong_password; fi
}

wrong_password() {
  echo "ERRO: há backups que não descriptografam. Confira BACKUP_PASSWORD." >&2
  exit 1
}

heartbeat() {
  [ -n "${BACKUP_HEARTBEAT_URL:-}" ] || return 0
  curl -fsS -m 10 -o /dev/null "$BACKUP_HEARTBEAT_URL" || echo "WARNING: backup heartbeat failed" >&2
}

# Deletes tars (only when a new one went up) and history runs older than BACKUP_RETENTION.
purge() {
  local keep="${BACKUP_RETENTION:-30d}" unit cutoff runs run
  if ! [[ "$keep" =~ ^([0-9]*[1-9][0-9]*)([smhdwMy])$ ]]; then
    echo "ERROR: unsupported BACKUP_RETENTION '$keep' (use one positive integer and s, m, h, d, w, M or y); nothing was deleted" >&2
    return 1
  fi
  case "${BASH_REMATCH[2]}" in
    s) unit=1 ;; m) unit=60 ;; h) unit=3600 ;; d) unit=86400 ;;
    w) unit=604800 ;; M) unit=2592000 ;; y) unit=31536000 ;;
  esac
  cutoff="$(date -u -d "@$(($(date +%s) - 10#${BASH_REMATCH[1]} * unit))" +%Y%m%dT%H%M%SZ)"
  if [ "$1" = tars ]; then rclone delete crypt: --min-age "$keep"; fi
  # By name: modification times are those of the original upload.
  runs="$(rclone lsf --dirs-only mirror:history)"
  for run in $runs; do
    run="${run%/}"
    if [[ "$run" =~ ^[0-9]{8}T[0-9]{6}Z$ && "$run" < "$cutoff" ]]; then rclone purge "mirror:history/$run"; fi
  done
}

backup() {
  local items=() f name ts tmp source found mirrored synced='' skipped='' uploaded='' rc=0
  check_password
  tmp="$(mktemp -d)"
  # Expandido agora: a variável local já não existe quando o trap roda.
  # shellcheck disable=SC2064
  trap "rm -rf '$tmp'" EXIT
  mkdir "$tmp/empty"
  ts="$(date -u +%Y%m%dT%H%M%SZ)"

  for name in attachments sends; do
    mirrored="$(rclone lsf -R --files-only "mirror:current/$name")"
    found=
    if [ -d "$data/$name" ]; then found="$(find "$data/$name/" -type f)"; fi
    source="$data/$name"
    if [ -z "$found" ]; then
      [ -n "$mirrored" ] || continue
      # Mass-loss guard: a wiped directory must not empty the mirror. Sends expire on their own.
      if [ "$name" = attachments ] && [ "$(wc -l <<<"$mirrored")" -gt 5 ]; then
        echo "ERROR: $data/$name is missing or empty but its mirror holds more than 5 files; not syncing it" >&2
        skipped=1
        continue
      fi
      source="$tmp/empty"
    fi
    rclone sync "$source" "mirror:current/$name" --backup-dir "mirror:history/$ts/$name"
    synced=1
  done

  for f in config.json rsa_key.pem rsa_key.der rsa_key.pub.der; do
    if [ -e "$data/$f" ]; then items+=("$f"); fi
  done
  if [ ${#items[@]} -gt 0 ]; then
    # tar retorna 1 quando um arquivo muda durante a leitura; acima disso é falha.
    tar -czf "$tmp/files.tar.gz" -C "$data" "${items[@]}" || rc=$?
    [ "$rc" -le 1 ] || exit "$rc"
    # Uploaded last: a tar means a backup finished.
    rclone copyto "$tmp/files.tar.gz" "crypt:files-$ts.tar.gz"
    uploaded=tars
  fi

  [ -z "$skipped" ] || return 1
  if [ -z "$synced$uploaded" ]; then
    echo "Nada para copiar."
  else
    purge "$uploaded"
    echo "Backup de arquivos enviado."
  fi
  heartbeat
}

restore() {
  local name="${1:-}" all mirrored since runs run keep=()
  check_password
  if [ -z "$name" ]; then
    all="$(list)"
    name="$(tail -n1 <<<"$all")"
    # Restauração automática nunca sobrescreve o que já está no volume.
    keep=(--skip-old-files)
  fi
  mirrored="$(rclone lsf -R --files-only mirror:)"
  if [ -z "$name" ] && [ -z "$mirrored" ]; then
    echo "Nenhum backup de arquivos no R2."
    return
  fi
  if [ -n "$name" ]; then rclone cat "crypt:$name" | tar -xzf - -C "$data" "${keep[@]}"; fi
  rclone copy mirror:current "$data" --ignore-existing

  # Point in time: also bring back what was removed after that instant.
  if [ -z "${1:-}" ] && [ -n "${RESTORE_TIMESTAMP:-}" ]; then
    since="${RESTORE_TIMESTAMP%Z}"
    since="${since%.*}"
    since="${since//[-:]/}Z"
    runs="$(rclone lsf --dirs-only mirror:history | sort -r)"
    for run in $runs; do
      run="${run%/}"
      if [[ ! "$run" < "$since" ]]; then rclone copy "mirror:history/$run" "$data" --ignore-existing; fi
    done
  fi
  echo "Arquivos restaurados de ${name:-mirror}."
}

restore_history() {
  local found
  check_password
  found="$(rclone lsf -R --files-only "mirror:history/$1")"
  if [ -z "$found" ]; then echo "ERROR: no history run $1" >&2; exit 1; fi
  rclone copy "mirror:history/$1" "$data"
  echo "Restored history run $1."
}

case "${1:-}" in
  backup) backup ;;
  list) list ;;
  restore) restore "${2:-}" ;;
  restore-history) restore_history "${2:?usage: $0 restore-history <ts>}" ;;
  loop)
    sleep "${BACKUP_INITIAL_DELAY:-5m}"
    while true; do
      "$0" backup || echo "ERRO: backup de arquivos falhou" >&2
      sleep "${BACKUP_INTERVAL:-24h}"
    done
    ;;
  *) echo "uso: $0 backup|list|restore [arquivo]|restore-history <ts>|loop" >&2; exit 2 ;;
esac
