# Project improvements: backup, image, CI and documentation

## Intent
Make the Vaultwarden + Litestream + R2 deployment safer, cheaper to back up, and usable by
people who read English, without risking existing data or existing backups.

## Goals
- Attachments and sends are uploaded once, not re-archived every day.
- A backup that silently stops working is noticed.
- The published image reports healthy and ships current Alpine packages and an SBOM.
- English documentation by default, with a pt-BR README, badges and a license.

## Non-goals and anti-goals
- No new service, scheduler, language or runtime dependency. Bash, rclone, tar, curl only.
- No change to how the database is replicated or restored.
- Failure: an existing `files/files-*.tar.gz` backup that the new image cannot restore.
- Failure: a deleted or wiped attachment that cannot be recovered within the retention window.

## Approaches
- **A. Docs and license only.** Fast; leaves the problems.
- **B. A plus CI and Docker fixes.** No data format risk; backup stays full every day and silent on failure.
- **C. B plus backup improvements.** Changes the file backup layout. **Chosen by the maintainer.**

## Design

### 1. File backup (`files-backup.sh`)
Two encrypted remotes, same `BACKUP_PASSWORD`:

    <bucket>/files/files-<ts>.tar.gz          config.json and rsa_key* only
    <bucket>/attachments/current/<name>/...   mirror of /data/attachments and /data/sends
    <bucket>/attachments/history/<ts>/<name>/ files removed or replaced by that run

The mirror is deliberately outside `files/`: an older image runs a recursive
`rclone delete --min-age` there and would delete it after a rollback.

- `backup`: `rclone sync <dir> current/<name> --backup-dir history/<ts>/<name>`. The tar is
  uploaded last: it keeps the meaning "a backup finished".
- Mass-loss guard (attachments only, since sends expire on their own): if the directory is
  missing or has no files while its mirror holds
  more than 5, do not sync it, log an error, skip the purge and the heartbeat, and exit
  non-zero. Partial mass loss is not detected.
- Retention, only after a successful run: delete old `files-*` tars (as today) and purge
  `history/<ts>` whose **directory name** is older than `BACKUP_RETENTION` (modification
  times are the original upload times, so `--min-age` would be wrong).
- Automatic restore: extract the newest tar with `--skip-old-files`, then copy `current/`
  with `--ignore-existing`. With `RESTORE_TIMESTAMP`, also copy the `history/<ts>/` runs
  newer than that instant. Older history is never copied, so deleted files do not come back
  and then live forever.
- `restore <tar>` (manual): as today, the tar overwrites; then `current/` with `--ignore-existing`.
- `restore-history <ts>` (manual, new): copy one history run back, to undo a bad sync.
- Old full tars keep working: they already contain attachments and sends. They age out
  through retention. No migration step.
- Wrong `BACKUP_PASSWORD` must still abort startup, also when only the mirror exists.
- Known limit, documented: an image older than this change restores keys and config only
  from new backups. After a rollback the mirror survives but is not restored by the old image.

### 2. Alerting
- `BACKUP_HEARTBEAT_URL` (optional): `curl` GET after a successful file backup, including
  the "nothing to back up" case. A failed ping never fails the backup.
- `LITESTREAM_HEARTBEAT_URL` (optional): Litestream's native `heartbeat-url`.
- A monitor such as healthchecks.io or Uptime Kuma alerts when pings stop. No failure ping.

### 3. Image
- `HEALTHCHECK` honors `PORT`.
- Base images pinned by tag and digest (Dependabot keeps both).

### 4. CI and repository
- Release `docker` job: `sbom: true`, `attestations: true` (needs `contents: write` for the
  SBOM upload), `cache: false`. `scan` stays off (maintainer decision): the latest rclone and
  Litestream still carry HIGH CVEs in Go dependencies, which would block every image. Turn it
  on when both release fixes. The Dockerfile runs `apk upgrade` for the Alpine packages.
- Apply `Diaszano/workflows` `scripts/github-standard.sh Diaszano/vaultkeeper` (ruleset,
  merge and security settings). Approved by the maintainer.
- Repository description in English.

### 5. Documentation
- `README.md` (English) and `README.pt-BR.md`, linked to each other, same content. Badges:
  CI, Security, release, license, GHCR.
- `LICENSE`: MIT, `Copyright (c) 2026 Diaszano`. README states that the image contains
  Vaultwarden (AGPL-3.0), Litestream (Apache-2.0) and rclone (MIT) under their own licenses.
- English comments, log and error messages, `.env.example`, task descriptions. The smoke
  test assertion on the restore log message changes with it.
- The PR template stays in pt-BR.

## Tests
`tests/smoke.sh` gains: healthy status with a non-default `PORT`; second backup does not
re-upload an unchanged attachment; a deleted attachment lands in history, stays deleted on a
plain restore and returns on a point-in-time restore; the mass-loss guard refuses; a legacy
full tar restores; heartbeat is pinged.

## Delivery
Three stacked PRs (gh-stack), no Jira card (repository pattern): image and CI; backup and
alerting; documentation and license.

## Left to the builder
Function layout inside the script, test helpers, README wording.
