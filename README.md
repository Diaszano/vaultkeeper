**English** · [Português (Brasil)](README.pt-BR.md)

# vaultkeeper

[![CI](https://github.com/Diaszano/vaultkeeper/actions/workflows/ci.yml/badge.svg)](https://github.com/Diaszano/vaultkeeper/actions/workflows/ci.yml)
[![Security](https://github.com/Diaszano/vaultkeeper/actions/workflows/security.yml/badge.svg)](https://github.com/Diaszano/vaultkeeper/actions/workflows/security.yml)
[![Latest release](https://img.shields.io/github/v/release/Diaszano/vaultkeeper)](https://github.com/Diaszano/vaultkeeper/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![GHCR](https://img.shields.io/badge/ghcr.io-diaszano%2Fvaultkeeper-blue)](https://github.com/Diaszano/vaultkeeper/pkgs/container/vaultkeeper)

[Vaultwarden](https://github.com/dani-garcia/vaultwarden) on Railway with SQLite, continuously replicated to Cloudflare R2 by [Litestream](https://litestream.io), with the files backed up by [rclone](https://rclone.org).

| Data | How it is backed up | Frequency and history | Encryption |
|---|---|---|---|
| `db.sqlite3` | Litestream, in `<bucket>/litestream/` | continuous (~1 s), 30 days of history | only R2's encryption at rest |
| `attachments/`, `sends/` | incremental mirror (`rclone crypt`), in `<bucket>/attachments/` | every 6 h; removed or replaced files are kept for `BACKUP_RETENTION` (30 days), then **deleted** | client-side, with `BACKUP_PASSWORD` |
| `rsa_key*`, `config.json` | `tar` + `rclone crypt`, in `<bucket>/files/` | every 6 h, kept for `BACKUP_RETENTION` | client-side, with `BACKUP_PASSWORD` |

> Litestream 0.5 does not encrypt on the client. Vault contents are already encrypted by Bitwarden, but e-mail addresses and other metadata are readable by anyone with access to the bucket.

On startup the database is restored if it does not exist in `/data` (or if you ask for it with `RESTORE_TIMESTAMP`). If the restore fails, the container stops without creating an empty database.

**Run a single replica.** Two instances writing to the same R2 path corrupt the backup.

## Variables

| Variable | Required | Description |
|---|---|---|
| `R2_BUCKET` | yes | Bucket name |
| `R2_ENDPOINT` | yes | `https://<ACCOUNT_ID>.r2.cloudflarestorage.com` (EU bucket: `.eu.r2...`) |
| `R2_ACCESS_KEY_ID` | yes | Access Key ID of the R2 token |
| `R2_SECRET_ACCESS_KEY` | yes | Secret Access Key of the R2 token |
| `BACKUP_PASSWORD` | yes | Password of the file backup. **Keep it outside this Vaultwarden**: without it the file backup cannot be read |
| `DOMAIN` | recommended | Public URL, with `https://` |
| `RAILWAY_DEPLOYMENT_DRAINING_SECONDS` | recommended | `30`. The default is 0, which cuts off Litestream's last upload |
| `SIGNUPS_ALLOWED` | no | Set to `false` after creating the accounts |
| `ADMIN_TOKEN` | no | Argon2 hash (`vaultwarden hash`); empty disables `/admin` |
| `ALLOW_EMPTY_DB` | no | `true` **only on the first install** |
| `RESTORE_TIMESTAMP` | no | Takes the database back to an instant, in UTC ending in `Z` (see below) |
| `LITESTREAM_PATH` | no | Replica prefix in the bucket (default `litestream`) |
| `BACKUP_INTERVAL` | no | Time between file backups (default `6h`) |
| `BACKUP_INITIAL_DELAY` | no | Wait before the first file backup (default `5m`) |
| `BACKUP_RETENTION` | no | How long old file backups and the file history are kept (default `30d`). One positive integer with `s`, `m` (minutes), `h`, `d`, `w`, `M` (months) or `y`. Does not change the database history |
| `BACKUP_HEARTBEAT_URL` | no | Gets a GET after each successful file backup. Point it at a monitor (healthchecks.io, Uptime Kuma) that alerts when the pings stop |
| `LITESTREAM_HEARTBEAT_URL` | no | Gets a GET every 5 min while database replication is healthy. A value that does not start with `http://` or `https://` is ignored, with a warning in the log |

The other [Vaultwarden variables](https://github.com/dani-garcia/vaultwarden/blob/main/.env.template) (SMTP, push and so on) work too. `DATA_FOLDER`, `DATABASE_URL`, `ENABLE_DB_WAL`, `CONFIG_FILE`, `RSA_KEY_FILENAME`, `ATTACHMENTS_FOLDER` and `SENDS_FOLDER` are fixed by the container, which refuses to start if `/data/config.json` sets one of them.

## Theme and pt-BR emails (optional)

The image ships a Catppuccin theme (Latte/Macchiato) with its own logo, and the emails in Brazilian Portuguese. They are off by default. To turn them on, set:

```
TEMPLATES_FOLDER=/usr/local/share/vaultkeeper/templates
```

The web vault and the Bitwarden apps already follow the device language, and the apps keep their own theme. See [templates/README.md](templates/README.md).

Also set `SMTP_EMBED_IMAGES=false`, or every email carries two unused image attachments.

## 1. Create the R2 bucket

1. In the Cloudflare dashboard, open **R2 Object Storage** → **Create bucket** (for example, `vaultwarden-backup`). Keep the bucket private.
2. In **R2** → **Manage API Tokens** → **Create API token**, choose **Object Read & Write** and restrict the token to that bucket.
3. Copy the **Access Key ID**, the **Secret Access Key** and the S3 endpoint. The secret is shown only once.

Do not create lifecycle rules that delete objects: the container already handles retention.

**What is encrypted.** Vault items are encrypted by the Bitwarden clients, and `BACKUP_PASSWORD` encrypts the file backups. The database replica is encrypted only if you set `LITESTREAM_SSE_KEY`; without it, email addresses, organization names, 2FA secrets and other metadata are readable by anyone who can read the bucket. Keep the token restricted to this bucket. The same token can also delete every backup, so export your vault from time to time and keep that copy offline.

### Encrypt the database replica

R2 encrypts the replica with a key you provide ([SSE-C](https://developers.cloudflare.com/r2/examples/ssec/)) and does not store it. The key travels to Cloudflare over HTTPS with each request, so this protects against a leaked R2 token, not against Cloudflare.

1. Generate a key with `openssl rand -base64 32` and keep a copy outside the server and outside this vault. **Losing it loses the database backup.**
2. Set `LITESTREAM_SSE_KEY` to it and `LITESTREAM_PATH` to a new path, such as `litestream-enc`, and deploy.
3. [Check the backup on your computer](#check-the-backup-on-your-computer) with both variables in `.env`.
4. Only then delete the old `litestream/` folder in the bucket: it is not encrypted.

The restore history starts again at the move. To go back to an earlier instant, remove both variables while the old folder still exists.

## 2. Deploy on Railway

Configuration is done in the dashboard; the repository has no `railway.toml`.

1. **New Project** → **Deploy from GitHub repo** → this repository (or your fork). Railway detects the `Dockerfile`.
2. Add a **Volume** to the service, mounted at `/data`. The container does not start without it.
3. Under **Variables**, add the variables from [`.env.example`](.env.example). On the first install, set `ALLOW_EMPTY_DB=true`.
4. Under **Settings**: **Healthcheck Path** `/alive`, **Replicas** 1, **Restart Policy** `On Failure`.
5. Under **Settings** → **Watch Paths**, enter `Dockerfile`, `entrypoint.sh`, `files-backup.sh`, `litestream.yml` and `templates/**`. This way the release commit, which only changes `CHANGELOG.md`, does not trigger another deploy.
6. Under **Settings** → **Networking**, generate the domain and put the URL in `DOMAIN`. The container listens on the port in Railway's `PORT` variable.
7. Create your account, then set `SIGNUPS_ALLOWED=false` and **remove `ALLOW_EMPTY_DB`**.
8. Check that the bucket now has `litestream/`, `files/` and, if there are attachments or sends, `attachments/`. The first file backup runs 5 minutes after startup.

With a volume, each redeploy has a few seconds of downtime.

## Updates

Dependabot opens PRs when there is a new version of Vaultwarden, Litestream or rclone. CI builds the image and tests `/alive`, backup and restore.

- **Patch**: merged automatically if the `pr-checks` and `quality` checks pass.
- **Minor and major**: manual review. Read the release notes first.

Railway deploys merges to `main`, including the automatic ones. A Vaultwarden patch release can migrate the database too.

If you set `BACKUP_RETENTION` with an earlier version of this repository, check the value: some forms that used to work, such as `1h30m`, are no longer accepted. With an unsupported value the file backup fails, no old backup is deleted and no heartbeat is sent.

## Restore

### Lost or new volume

Mount an empty volume at `/data`, keep the same variables (without `ALLOW_EMPTY_DB`) and deploy. The database and the files come back on their own.

In the bucket, the files are laid out like this:

```text
files/files-<ts>.tar.gz                  config.json and rsa_key*
attachments/current/{attachments,sends}  current mirror
attachments/history/<ts>/                what the backup at <ts> removed or replaced
```

File names inside `files/` and `attachments/` are encrypted. Older backups, with the attachments inside the tar, still restore.

**The history is not permanent.** A successful backup deletes history runs older than `BACKUP_RETENTION`, so a file removed or overwritten in `/data` can be recovered only within that window.

If `attachments/` is empty or missing and its mirror holds more than 5 files, the backup does not sync it, deletes nothing old, sends no heartbeat and ends with an error. This guard covers `attachments/` only, not `sends/` (sends expire on their own). Partial loss is not detected: the missing files move to the history and are gone after `BACKUP_RETENTION`.

If the loss was not intended, `files-backup.sh restore` brings back what is missing. If you deleted everything on purpose, the error repeats until there is a new file in the directory.

### Take the database back to an instant

Set `RESTORE_TIMESTAMP` in UTC, for example `2026-12-27T12:00:00Z`. On the next deploy the database is restored to that instant and the previous one is kept as `/data/db.sqlite3.before-restore-*`. Each value is applied only once. Attachments and sends removed after that instant come back too, if they are still in the history. Files already on the volume are not overwritten. Only UTC ending in `Z` is accepted; `+00:00` is refused. The database history goes back 30 days. **Remove the variable afterwards.**

### Restore files by hand

With `railway ssh` into the service:

```sh
files-backup.sh list                                     # available tar backups
files-backup.sh restore files-20261227T030000Z.tar.gz    # overwrites from the tar; from the mirror, only what is missing
files-backup.sh restore-history 20261227T030000Z         # brings back what the backup at that time removed or replaced
files-backup.sh backup                                   # runs a backup now
```

The `<ts>` for `restore-history` is the timestamp in the tar names shown by `list`. It overwrites files in `/data` with the versions from that run.

Restart the service after restoring `rsa_key*` or `config.json`.

### Check the backup on your computer

With a filled-in `.env`, restore only the database into a local file:

```sh
docker build -t vw .
docker run --rm --env-file .env -v "$PWD/restore:/out" \
  --entrypoint litestream vw restore -integrity-check full -o /out/db.sqlite3 /data/db.sqlite3
```

Do not start the full container against the same bucket while production is running: that would be two writers. Delete the `restore/` directory afterwards.

## Roll back to the previous version

**Limit of the file backups:** an image older than the incremental mirror restores only `rsa_key*` and `config.json` from the new backups. The `attachments/` mirror stays in the bucket, but that image does not restore it; go back to a current image to recover it.

A new version can migrate the database, and the old one may not open the migrated database. So roll back the code **and** the database:

1. Note the time (UTC) of the update's deploy, under **Deployments** on Railway, and pick an instant shortly before it. **Everything saved after it is lost**; export the vaults first, if you can.
2. In `.github/dependabot.yml`, inside the `docker` entry, ignore the bad version. Without this the PR comes back, and a patch would be merged again:

   ```yaml
       ignore:
         - dependency-name: vaultwarden/server
           versions: ["X.Y.Z"]
   ```

3. On a `revert/<description>` branch, revert the update commit (`git revert --no-commit <sha>`), include step 2, commit as `revert: roll back vaultwarden` and open the PR. `git revert` without `--no-commit` produces a message that `pr-checks` rejects.
4. When the deploy of the old version finishes (or fails), set `RESTORE_TIMESTAMP` to the chosen instant.
5. After checking the result, remove `RESTORE_TIMESTAMP`.

Accounts created with or migrated to V2 encryption (Vaultwarden 1.38) do not go back to V1 and require clients 2026.10.1 or newer.

## GHCR image

Each version published by semantic-release also becomes a `linux/amd64` and `linux/arm64` image, tagged `X.Y.Z`, `X.Y`, `X` and `latest`:

```sh
docker pull ghcr.io/diaszano/vaultkeeper:latest
```

The version is this repository's, not Vaultwarden's. Each image ships with an SBOM and provenance, and its Alpine packages are upgraded at build time. It is **not** scanned: the latest rclone and Litestream releases still carry HIGH CVEs in Go dependencies, which would block every image. Pre-releases produce no image, and Railway keeps building from the `Dockerfile`.

## GitHub repository setup

The workflows use the ones in [Diaszano/workflows](https://github.com/Diaszano/workflows). The branch ruleset is **already applied** to this repository; follow these steps for a fork, before its first PR, replacing `<owner>/<repo>`:

1. Install the release app on the repository and add the `RELEASE_APP_ID` variable and the `RELEASE_APP_PRIVATE_KEY` secret.
2. Add both to the Dependabot secrets as well:

   ```sh
   gh secret set RELEASE_APP_PRIVATE_KEY --app dependabot -R <owner>/<repo> < key.pem
   gh secret set RELEASE_APP_ID --app dependabot -R <owner>/<repo> --body "<client id>"
   ```

3. In a clone of `Diaszano/workflows`, apply the standard: `scripts/github-standard.sh <owner>/<repo>`.

**Do not skip step 3.** Auto-merge waits for the ruleset's required checks. Without them, a patch PR can be merged untested.

| Workflow | What it does |
|---|---|
| `ci.yml` | `pr-checks` (branch, title and commits) and `quality` (`mise run ci`) |
| `release.yml` | semantic-release after CI on `main` (or a pre-release), and the GHCR image |
| `auto-merge.yml` | merges Dependabot patches |
| `security.yml` | Gitleaks and dependency review |
| `mise-tools.yml` | weekly PR for the tools in `mise.toml`, merged on its own |

## Development

With [mise](https://mise.jdx.dev) and Docker:

```sh
mise install        # tools from mise.toml
mise run hooks      # installs the hk hooks (once per clone)
mise run ci         # everything CI runs
```

The hooks: `pre-commit` (gitleaks and file hygiene), `commit-msg` (Conventional Commits) and `pre-push` (`tests/smoke.sh`).

## License

The files in this repository are under the [MIT License](LICENSE). The image contains software under its own licenses: [Vaultwarden](https://github.com/dani-garcia/vaultwarden) (AGPL-3.0), [Litestream](https://github.com/benbjohnson/litestream) (Apache-2.0) and [rclone](https://github.com/rclone/rclone) (MIT).
