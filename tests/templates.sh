#!/usr/bin/env bash
# Fails when Vaultwarden changes a template we translated or theme: update ours, then the checksums.
set -euo pipefail
cd "$(dirname "$0")/.."

version="$(sed -nE 's#^FROM vaultwarden/server:([0-9.]+)-alpine.*#\1#p' Dockerfile)"
[ -n "$version" ] || { echo "ERROR: Vaultwarden version not found in the Dockerfile" >&2; exit 1; }
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -fsSL "https://github.com/dani-garcia/vaultwarden/archive/refs/tags/$version.tar.gz" | tar -xz -C "$tmp"
upstream="$tmp/vaultwarden-$version/src/static/templates"

sums="$PWD/templates/upstream.sha256"
(cd "$upstream" && shasum -a 256 -c --quiet "$sums")
diff <(cd "$upstream/email" && ls) <(ls templates/email)
echo "Templates match Vaultwarden $version."
