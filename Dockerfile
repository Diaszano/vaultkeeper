# Pinned versions: Dependabot opens a PR when a new one is out.
FROM litestream/litestream:0.5.21@sha256:6b1f965e3f8d6bc6b8b6664f956526b340e10b5f7ae04dc2b51c9cbce097d1a1 AS litestream
FROM rclone/rclone:1.76.1@sha256:62dae32d3bf7a5d665b6bdb184ae8a154f94a4ef3481de0172d9f25768166134 AS rclone
FROM vaultwarden/server:1.38.0-alpine@sha256:2a74f1a9c84a5c51a516e506628b0ceadc4b86d59612857a724f4a0f91aa9707

# The scripts use bash and GNU tar's --skip-old-files.
RUN apk upgrade --no-cache && apk add --no-cache bash tar

COPY --from=litestream /usr/local/bin/litestream /usr/local/bin/litestream
COPY --from=rclone /usr/local/bin/rclone /usr/local/bin/rclone
COPY litestream.yml /etc/litestream.yml
COPY --chmod=755 entrypoint.sh files-backup.sh /usr/local/bin/
# Used only when TEMPLATES_FOLDER points here.
COPY templates /usr/local/share/vaultkeeper/templates

# The base image probes ROCKET_PORT; the entrypoint lets PORT override it.
HEALTHCHECK --interval=60s --timeout=10s CMD ROCKET_PORT="${PORT:-$ROCKET_PORT}" /healthcheck.sh

CMD ["/usr/local/bin/entrypoint.sh"]
