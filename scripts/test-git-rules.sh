#!/usr/bin/env bash
# Keeps commitlint.config.mjs in line with the pr-checks CI action.
set -euo pipefail

bad=0

expect() {
  local want="$1" input="$2" got=ok
  shift 2
  "$@" >/dev/null 2>&1 || got=fail
  if [[ "$got" != "$want" ]]; then
    echo "FAIL: \"$input\" = $got, want $want" >&2
    bad=1
  fi
}

message() {
  expect "$1" "$2" commitlint <<<"$(printf '%b' "$2")"
}

# The branch rule reads HEAD, so a throwaway repository stands in for each branch name.
# Inside a git hook these point at the real repository, whose HEAD must not be touched.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
repo="$(mktemp -d)"
trap 'rm -rf "$repo"' EXIT
git init --quiet "$repo"
export GIT_DIR="$repo/.git"

branch() {
  git symbolic-ref HEAD "refs/heads/$2"
  expect "$1" "$2" commitlint <<<'feat: add login'
  git symbolic-ref HEAD refs/heads/main
}

git symbolic-ref HEAD refs/heads/main

message ok 'feat: add login'
message ok 'fix(api)!: handle nil\n\nbody'
message ok 'Merge branch main into feat/x'
message ok 'fixup! feat: add login'
message fail 'add login'
message fail 'feat:add login'
message fail 'Feat: add login'
message fail 'Revert "feat: add login"'
message fail 'feat: add login\nbody without a blank line'
message fail "feat: $(printf 'a%.0s' {1..95})"

branch ok main
branch ok feat/add-login
branch ok hotfix/x-1
branch ok dependabot/go_modules/x
branch fail feature/add-login
branch fail feat/Add-Login
branch fail feat/add_login
branch fail add-login

exit "$bad"
