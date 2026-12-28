# Versões fixas: o Dependabot abre um PR quando sai uma nova.
FROM litestream/litestream:0.5.21 AS litestream
FROM rclone/rclone:1.76.1 AS rclone
FROM vaultwarden/server:1.38.0-alpine

# Os scripts usam bash e o --skip-old-files do tar GNU.
RUN apk add --no-cache bash tar

COPY --from=litestream /usr/local/bin/litestream /usr/local/bin/litestream
COPY --from=rclone /usr/local/bin/rclone /usr/local/bin/rclone
COPY litestream.yml /etc/litestream.yml
COPY --chmod=755 entrypoint.sh files-backup.sh /usr/local/bin/

CMD ["/usr/local/bin/entrypoint.sh"]
