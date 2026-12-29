# Templates

Used when `TEMPLATES_FOLDER` points to this folder inside the image.

- `email/`: Vaultwarden's email templates translated to pt-BR.
- `scss/user.vaultwarden.scss.hbs`: Catppuccin Latte (light) and Macchiato (dark) colors and the logo.
- `logo.png`: the logo, also loaded by the emails from this repository.

`upstream.sha256` holds the checksums of the original templates. `tests/templates.sh` fails when a Vaultwarden
update changes one of them: update ours to match, then the checksum.

The email templates derive from [Vaultwarden](https://github.com/dani-garcia/vaultwarden) and keep its AGPL-3.0 license.
