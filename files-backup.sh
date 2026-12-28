#!/usr/bin/env bash
# Backup do que o Litestream não cobre: anexos, sends, chaves RSA e config.json.
# Uso: files-backup.sh backup | list | restore [arquivo] | loop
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

data=/data

list() { rclone lsf crypt: --files-only | sort; }

backup() {
  local items=() f tmp rc=0
  for f in attachments sends config.json rsa_key.pem rsa_key.der rsa_key.pub.der; do
    if [ -e "$data/$f" ]; then items+=("$f"); fi
  done
  if [ ${#items[@]} -eq 0 ]; then echo "Nada para copiar."; return; fi

  tmp="$(mktemp)"
  # Expandido agora: a variável local já não existe quando o trap roda.
  # shellcheck disable=SC2064
  trap "rm -f '$tmp'" EXIT
  # tar retorna 1 quando um arquivo muda durante a leitura; acima disso é falha.
  tar -czf "$tmp" -C "$data" "${items[@]}" || rc=$?
  [ "$rc" -le 1 ] || exit "$rc"
  rclone copyto "$tmp" "crypt:files-$(date -u +%Y%m%dT%H%M%SZ).tar.gz"
  # Só apaga os antigos depois que o novo subiu.
  rclone delete crypt: --min-age "${BACKUP_RETENTION:-30d}"
  echo "Backup de arquivos enviado."
}

restore() {
  local name="${1:-}" all raw keep=()
  if [ -z "$name" ]; then
    all="$(list)"
    name="$(tail -n1 <<<"$all")"
    # Restauração automática nunca sobrescreve o que já está no volume.
    keep=(--skip-old-files)
  fi
  if [ -z "$name" ]; then
    # Com a senha errada o rclone esconde os arquivos em vez de falhar.
    raw="$(rclone lsf "r2:$R2_BUCKET/files" --files-only)"
    if [ -n "$raw" ]; then
      echo "ERRO: há backups que não descriptografam. Confira BACKUP_PASSWORD." >&2
      exit 1
    fi
    echo "Nenhum backup de arquivos no R2."
    return
  fi
  rclone cat "crypt:$name" | tar -xzf - -C "$data" "${keep[@]}"
  echo "Arquivos restaurados de $name."
}

case "${1:-}" in
  backup) backup ;;
  list) list ;;
  restore) restore "${2:-}" ;;
  loop)
    sleep "${BACKUP_INITIAL_DELAY:-5m}"
    while true; do
      "$0" backup || echo "ERRO: backup de arquivos falhou" >&2
      sleep "${BACKUP_INTERVAL:-24h}"
    done
    ;;
  *) echo "uso: $0 backup|list|restore [arquivo]|loop" >&2; exit 2 ;;
esac
