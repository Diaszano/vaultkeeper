# Project Improvements Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Harden the image and CI, make the file backup incremental and observable, and ship English + pt-BR documentation with an MIT license.

**Architecture:** Same single container and Bash scripts. Attachments move to an `rclone sync` mirror with history; keys and config stay in the daily tar. Three stacked PRs, one per task.

**Tech Stack:** Bash, rclone 1.76, Litestream 0.5.21, Docker, GitHub Actions (`Diaszano/workflows@v2`).

**Spec:** `docs/superpowers/specs/2026-12-28-project-improvements-design.md`

## Global Constraints
- No new service, scheduler, language or runtime dependency. Bash, rclone, tar, curl only.
- No change to how the database is replicated or restored.
- An existing `files/files-*.tar.gz` backup must still restore.
- New code, comments and messages in English. PR template stays pt-BR.
- Commits: Conventional Commits in English, no AI attribution trailer, no Jira key.
- PR titles in English; PR bodies in pt-BR.
- Verification for every task: `mise run ci` passes (needs Docker).

## Review Focus
- `BACKUP_PASSWORD` changed while the volume exists: `backup` must fail, not start a second set under the new password.
- Attachment names with spaces or non-ASCII characters must back up and restore.
- `BACKUP_RETENTION` in an unsupported form (e.g. `1h30m`): fail with a message, purge nothing.
- `RESTORE_TIMESTAMP` with an offset (`+00:00`): refuse with a message before touching the database.
- An unreachable heartbeat URL must not fail the backup or stop the container.

---

### Task 1: Image and CI (branch `fix/image-healthcheck-and-scan`)

**Files:** Modify `Dockerfile`, `.github/workflows/release.yml`, `tests/smoke.sh`.

**Produces:** `HEALTHCHECK` in the Dockerfile that reads `PORT`.

- [ ] **Step 1: Failing test** in `tests/smoke.sh`, after the first `/alive` check: the image healthcheck command (`docker inspect -f '{{index .Config.Healthcheck.Test 1}}' "$image"`) succeeds through `docker exec "$id-app" sh -c` for a container started with `PORT=8080` (`start` needs to publish the matching port, or the check runs after waiting for the log line that Rocket launched).
- [ ] **Step 2:** `bash tests/smoke.sh` fails on that assertion.
- [ ] **Step 3:** Add `HEALTHCHECK --interval=60s --timeout=10s CMD ROCKET_PORT="${PORT:-$ROCKET_PORT}" /healthcheck.sh`.
- [ ] **Step 4:** Pin the three `FROM` lines as `name:tag@sha256:<index digest>` (`docker buildx imagetools inspect name:tag`).
- [ ] **Step 5:** In the `docker` job of `release.yml`: `scan: true`, `sbom: true`, `attestations: true`, permissions `contents: write` + `packages: write`.
- [ ] **Step 6:** `mise run ci` passes. Commit `fix: honor PORT in the healthcheck and scan released images`.

### Task 2: Incremental backup and heartbeats (branch `feat/incremental-backup`)

**Files:** Modify `files-backup.sh`, `entrypoint.sh`, `litestream.yml`, `tests/smoke.sh`, `.env.example`, `README.md` (variables table and restore section only).

**Interfaces (produces):**
- rclone remotes `crypt:` → `r2:$R2_BUCKET/files` (unchanged), `mirror:` → `r2:$R2_BUCKET/attachments`, same password.
- `mirror:current/{attachments,sends}`, `mirror:history/<ts>/{attachments,sends}`, `<ts>` = `%Y%m%dT%H%M%SZ`.
- `files-backup.sh backup | list | restore [tar] | restore-history <ts> | loop`.
- Env: `BACKUP_HEARTBEAT_URL`, `LITESTREAM_HEARTBEAT_URL`, both optional.

**Behavior:**
- `backup`: refuse if the raw remotes hold objects but their crypt views are empty. For each of `attachments`, `sends`: mirror count from `rclone lsf -R --files-only` (a listing error aborts). Local missing/empty and count > 5: log error, skip that sync; at the end skip the purge and heartbeat and exit 1. Local missing/empty and count 1..5: sync from an empty directory. Otherwise `rclone sync "$data/$name" "mirror:current/$name" --backup-dir "mirror:history/$ts/$name"`. Then upload the tar (`config.json`, `rsa_key*` only).
- Purge: `rclone delete crypt: --min-age` as today; `rclone purge mirror:history/<ts>` for names lower than `now - BACKUP_RETENTION`. Accept one integer with suffix `s m h d w M y`; anything else is an error. Use `date -u -d @<epoch>` (BusyBox).
- Heartbeat: `curl -fsS -m 10 -o /dev/null`, after success and after "nothing to back up"; failure only warns.
- `restore` (no argument): newest tar with `--skip-old-files`; `rclone copy mirror:current "$data" --ignore-existing`; if `RESTORE_TIMESTAMP` is non-empty, copy each `history/<ts>` with `<ts>` greater than it, newest first, `--ignore-existing`. "Nothing to restore" only when there is no tar and no mirror object.
- `restore <tar>`: tar overwrites, then `current` with `--ignore-existing`. `restore-history <ts>`: `rclone copy mirror:history/<ts> "$data"`.
- `entrypoint.sh`: call `RESTORE_TIMESTAMP="$pending" files-backup.sh restore`; die early if `RESTORE_TIMESTAMP` is set and does not match `^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?Z$` (drop the fraction before comparing).
- `litestream.yml`: top-level `heartbeat-url: ${LITESTREAM_HEARTBEAT_URL}`.

- [ ] **Step 1: Failing tests** in `tests/smoke.sh`, assertions:
  - two backups with an unchanged attachment: the second transfers no attachment (object modtime/listing under `attachments/current` unchanged on the S3 server);
  - delete an attachment, back up: it is under `history/`; a plain restore on an empty volume does not bring it back; a restore with a `RESTORE_TIMESTAMP` before the deletion does;
  - attachment named `a b é.txt` round-trips;
  - 6 mirrored files and an emptied `attachments/`: `backup` exits non-zero and `current/` keeps 6;
  - `BACKUP_PASSWORD=other files-backup.sh backup` exits non-zero and adds no object;
  - `BACKUP_RETENTION=1h30m`: exits non-zero; `BACKUP_RETENTION=1s` after a deletion purges `history/`;
  - a legacy tar (contains `attachments/`) built and uploaded with `rclone crypt` restores on an empty volume;
  - `RESTORE_TIMESTAMP=2026-01-01T00:00:00+00:00`: container exits non-zero, database untouched;
  - `BACKUP_HEARTBEAT_URL` pointing at a listener container receives a request; pointing at a closed port, `backup` still exits 0.
- [ ] **Step 2:** `bash tests/smoke.sh` fails on the first new assertion.
- [ ] **Step 3:** Implement the behavior above.
- [ ] **Step 4:** Document the new layout, variables and the image-rollback limit in `.env.example` and `README.md`.
- [ ] **Step 5:** `mise run ci` passes. Commit `feat: back up attachments incrementally and add heartbeats`.

### Task 3: Documentation and license (branch `docs/bilingual-readme`)

**Files:** Modify `README.md`, `.env.example`, `Dockerfile`, `entrypoint.sh`, `files-backup.sh`, `litestream.yml`, `tests/smoke.sh`, `hk.pkl`, `.github/dependabot.yml`; create `README.pt-BR.md`, `LICENSE`.

- [ ] **Step 1:** Translate comments, log/error messages and `.env.example` to English, updating the smoke test's `grep` on the restore message in the same edit. No logic changes. In `hk.pkl`, update the comment that says the repository is in Portuguese.
- [ ] **Step 2:** `LICENSE`: MIT text, `Copyright (c) 2026 Diaszano`.
- [ ] **Step 3:** `README.md` in English and `README.pt-BR.md` with the same sections, a language switch line at the top, badges (CI `actions/workflows/ci.yml/badge.svg`, Security `security.yml`, latest release, license, GHCR `ghcr.io/diaszano/vaultkeeper`), and a License section naming Vaultwarden (AGPL-3.0), Litestream (Apache-2.0), rclone (MIT). Every command and variable must match the scripts.
- [ ] **Step 4:** `mise run ci` passes; `grep -nP '[ãõçéíóúâêô]'` outside `README.pt-BR.md`, `CHANGELOG.md`, the PR template and `docs/` finds only intentional test data. Commit `docs: add english and pt-br readme with mit license`.

### Delivery (main session)
- [ ] Apply `scripts/github-standard.sh Diaszano/vaultkeeper` and set the English repository description.
- [ ] Push the stack with gh-stack and open the three PRs; confirm checks pass. Do not merge.
