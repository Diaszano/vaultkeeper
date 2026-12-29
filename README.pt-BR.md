[English](README.md) · **Português (Brasil)**

# vaultkeeper

[![CI](https://github.com/Diaszano/vaultkeeper/actions/workflows/ci.yml/badge.svg)](https://github.com/Diaszano/vaultkeeper/actions/workflows/ci.yml)
[![Security](https://github.com/Diaszano/vaultkeeper/actions/workflows/security.yml/badge.svg)](https://github.com/Diaszano/vaultkeeper/actions/workflows/security.yml)
[![Latest release](https://img.shields.io/github/v/release/Diaszano/vaultkeeper)](https://github.com/Diaszano/vaultkeeper/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![GHCR](https://img.shields.io/badge/ghcr.io-diaszano%2Fvaultkeeper-blue)](https://github.com/Diaszano/vaultkeeper/pkgs/container/vaultkeeper)

[Vaultwarden](https://github.com/dani-garcia/vaultwarden) no Railway com SQLite, replicado continuamente para o Cloudflare R2 pelo [Litestream](https://litestream.io), com os arquivos copiados pelo [rclone](https://rclone.org).

| Dado | Como é copiado | Frequência e histórico | Criptografia |
|---|---|---|---|
| `db.sqlite3` | Litestream, em `<bucket>/litestream/` | contínua (~1 s), 30 dias de histórico | apenas a do R2, em repouso |
| `attachments/`, `sends/` | espelho incremental (`rclone crypt`), em `<bucket>/attachments/` | a cada 6 h; removidos ou substituídos ficam por `BACKUP_RETENTION` (30 dias) e depois são **apagados** | no cliente, com `BACKUP_PASSWORD` |
| `rsa_key*`, `config.json` | `tar` + `rclone crypt`, em `<bucket>/files/` | a cada 6 h, mantidos por `BACKUP_RETENTION` | no cliente, com `BACKUP_PASSWORD` |

> O Litestream 0.5 não criptografa no cliente. O conteúdo dos cofres já é criptografado pelo Bitwarden, mas e-mails e outros metadados ficam legíveis para quem tiver acesso ao bucket.

Na inicialização, o banco é restaurado se não existir em `/data` (ou se você pedir com `RESTORE_TIMESTAMP`). Se a restauração falhar, o container para sem criar um banco vazio.

**Use uma única réplica.** Duas instâncias gravando no mesmo caminho do R2 corrompem o backup.

## Variáveis

| Variável | Obrigatória | Descrição |
|---|---|---|
| `R2_BUCKET` | sim | Nome do bucket |
| `R2_ENDPOINT` | sim | `https://<ACCOUNT_ID>.r2.cloudflarestorage.com` (bucket na UE: `.eu.r2...`) |
| `R2_ACCESS_KEY_ID` | sim | Access Key ID do token do R2 |
| `R2_SECRET_ACCESS_KEY` | sim | Secret Access Key do token do R2 |
| `BACKUP_PASSWORD` | sim | Senha do backup de arquivos. **Guarde fora deste Vaultwarden**: sem ela o backup de arquivos não pode ser lido |
| `DOMAIN` | recomendada | URL pública, com `https://` |
| `RAILWAY_DEPLOYMENT_DRAINING_SECONDS` | recomendada | `30`. O padrão é 0 e corta o último envio do Litestream |
| `SIGNUPS_ALLOWED` | não | Coloque `false` depois de criar as contas |
| `ADMIN_TOKEN` | não | Hash Argon2 (`vaultwarden hash`); vazio desativa `/admin` |
| `ALLOW_EMPTY_DB` | não | `true` **só na primeira instalação** |
| `RESTORE_TIMESTAMP` | não | Volta o banco para um instante, em UTC terminado em `Z` (ver abaixo) |
| `LITESTREAM_PATH` | não | Prefixo da réplica no bucket (padrão `litestream`) |
| `BACKUP_INTERVAL` | não | Intervalo entre backups de arquivos (padrão `6h`) |
| `BACKUP_INITIAL_DELAY` | não | Espera antes do primeiro backup de arquivos (padrão `5m`) |
| `BACKUP_RETENTION` | não | Por quanto tempo os backups antigos e o histórico de arquivos são mantidos (padrão `30d`). Um inteiro positivo com `s`, `m` (minutos), `h`, `d`, `w`, `M` (meses) ou `y`. Não altera o histórico do banco |
| `BACKUP_HEARTBEAT_URL` | não | Recebe um GET após cada backup de arquivos com sucesso. Use um monitor (healthchecks.io, Uptime Kuma) que avise quando os pings pararem |
| `LITESTREAM_HEARTBEAT_URL` | não | Recebe um GET a cada 5 min enquanto a replicação do banco está saudável. Um valor que não começa com `http://` ou `https://` é ignorado, com um aviso no log |

As demais [variáveis do Vaultwarden](https://github.com/dani-garcia/vaultwarden/blob/main/.env.template) (SMTP, push etc.) também funcionam. `DATA_FOLDER`, `DATABASE_URL`, `ENABLE_DB_WAL`, `CONFIG_FILE`, `RSA_KEY_FILENAME`, `ATTACHMENTS_FOLDER` e `SENDS_FOLDER` são fixadas pelo container, que não inicia se o `/data/config.json` definir alguma delas.

## Tema e e-mails em pt-BR (opcional)

A imagem traz um tema Catppuccin (Latte/Macchiato) com logo própria e os e-mails em português. Vêm desligados. Para ligar, defina:

```
TEMPLATES_FOLDER=/usr/local/share/vaultkeeper/templates
```

O web vault e os apps do Bitwarden já seguem o idioma do aparelho, e os apps mantêm o próprio tema. Veja [templates/README.md](templates/README.md).

Defina também `SMTP_EMBED_IMAGES=false`, senão todo e-mail leva dois anexos de imagem sem uso.

## 1. Criar o bucket no R2

1. No painel da Cloudflare, abra **R2 Object Storage** → **Create bucket** (por exemplo, `vaultwarden-backup`). Deixe o bucket privado.
2. Em **R2** → **Manage API Tokens** → **Create API token**, escolha **Object Read & Write** e restrinja o token a esse bucket.
3. Copie o **Access Key ID**, o **Secret Access Key** e o endpoint S3. O secret só aparece uma vez.

Não crie regras de lifecycle que apaguem objetos: a retenção já é feita pelo container.

**O que é criptografado.** Os itens do cofre são cifrados pelos clientes Bitwarden, e a `BACKUP_PASSWORD` cifra os backups de arquivos. A réplica do banco só é cifrada se você definir `LITESTREAM_SSE_KEY`; sem ela, e-mails, nomes de organizações, segredos de 2FA e outros metadados podem ser lidos por quem tiver acesso de leitura ao bucket. Mantenha o token restrito a este bucket. O mesmo token também apaga todos os backups, então exporte o cofre de tempos em tempos e guarde a cópia offline.

### Criptografar a réplica do banco

O R2 cifra a réplica com uma chave sua ([SSE-C](https://developers.cloudflare.com/r2/examples/ssec/)) e não a guarda. A chave vai até a Cloudflare por HTTPS em cada pedido, então isso protege contra um token do R2 vazado, não contra a Cloudflare.

1. Gere a chave com `openssl rand -base64 32` e guarde uma cópia fora do servidor e fora deste cofre. **Perder a chave é perder o backup do banco.**
2. Defina `LITESTREAM_SSE_KEY` com ela e `LITESTREAM_PATH` com um caminho novo, como `litestream-enc`, e faça o deploy.
3. Confira o backup no seu computador (seção de restauração) com as duas variáveis no `.env`.
4. Só então apague a pasta `litestream/` antiga do bucket: ela não é cifrada.

O histórico de restauração recomeça na mudança. Para voltar a um instante anterior, remova as duas variáveis enquanto a pasta antiga existir.

## 2. Deploy no Railway

A configuração é feita no painel; o repositório não tem `railway.toml`.

1. **New Project** → **Deploy from GitHub repo** → este repositório (ou o seu fork). O Railway detecta o `Dockerfile`.
2. Adicione um **Volume** ao serviço, montado em `/data`. Sem ele o container não inicia.
3. Em **Variables**, cadastre as variáveis de [`.env.example`](.env.example). Na primeira instalação, use `ALLOW_EMPTY_DB=true`.
4. Em **Settings**: **Healthcheck Path** `/alive`, **Replicas** 1, **Restart Policy** `On Failure`.
5. Em **Settings** → **Watch Paths**, informe `Dockerfile`, `entrypoint.sh`, `files-backup.sh`, `litestream.yml` e `templates/**`. Assim o commit de release, que só muda o `CHANGELOG.md`, não provoca outro deploy.
6. Em **Settings** → **Networking**, gere o domínio e coloque a URL em `DOMAIN`. O container escuta na porta da variável `PORT` do Railway.
7. Crie sua conta, depois defina `SIGNUPS_ALLOWED=false` e **remova `ALLOW_EMPTY_DB`**.
8. Confira no bucket se apareceram as pastas `litestream/`, `files/` e, havendo anexos ou sends, `attachments/`. O primeiro backup de arquivos roda 5 minutos após a inicialização.

Com volume, cada redeploy tem alguns segundos de indisponibilidade.

## Atualizações

O Dependabot abre PRs quando há versão nova do Vaultwarden, do Litestream ou do rclone. O CI constrói a imagem e testa `/alive`, backup e restauração.

- **Patch**: merge automático se os checks `pr-checks` e `quality` passarem.
- **Minor e major**: revisão manual. Leia as notas da versão antes.

O Railway publica os merges na `main`, inclusive os automáticos. Uma versão patch do Vaultwarden também pode migrar o banco.

Se você definiu `BACKUP_RETENTION` com uma versão anterior deste repositório, confira o valor: algumas formas que funcionavam, como `1h30m`, não são mais aceitas. Com um valor não suportado, o backup de arquivos falha, nenhum backup antigo é apagado e nenhum heartbeat é enviado.

## Restaurar

### Volume perdido ou novo

Monte um volume vazio em `/data`, mantenha as mesmas variáveis (sem `ALLOW_EMPTY_DB`) e faça o deploy. O banco e os arquivos voltam sozinhos.

No bucket, os arquivos ficam assim:

```text
files/files-<ts>.tar.gz                  config.json e rsa_key*
attachments/current/{attachments,sends}  espelho atual
attachments/history/<ts>/                o que o backup de <ts> removeu ou substituiu
```

Os nomes dentro de `files/` e `attachments/` são criptografados. Backups antigos, com anexos dentro do tar, continuam restaurando.

**O histórico não é permanente.** Um backup com sucesso apaga as execuções do histórico mais antigas que `BACKUP_RETENTION`, então um arquivo removido ou sobrescrito em `/data` só pode ser recuperado dentro dessa janela.

Se `attachments/` estiver vazia ou ausente e o espelho dela tiver mais de 5 arquivos, o backup não a sincroniza, não apaga nada antigo, não envia heartbeat e termina com erro. Essa proteção vale só para `attachments/`, não para `sends/` (sends expiram sozinhos). Perda parcial não é detectada: os arquivos que faltam vão para o histórico e somem depois de `BACKUP_RETENTION`.

Se a perda não foi intencional, `files-backup.sh restore` traz de volta o que falta. Se você apagou tudo de propósito, o erro se repete até existir um arquivo novo no diretório.

### Voltar o banco para um instante

Defina `RESTORE_TIMESTAMP` em UTC, por exemplo `2026-12-27T12:00:00Z`. No deploy seguinte, o banco é restaurado para esse instante e o anterior fica em `/data/db.sqlite3.before-restore-*`. Cada valor é aplicado uma única vez. Os anexos e sends removidos depois desse instante também voltam, se ainda estiverem no histórico. Arquivos que já estão no volume não são sobrescritos. Só vale UTC terminado em `Z`; `+00:00` é recusado. O histórico do banco cobre 30 dias. **Remova a variável depois.**

### Restaurar arquivos manualmente

Com `railway ssh` no serviço:

```sh
files-backup.sh list                                     # backups em tar disponíveis
files-backup.sh restore files-20261227T030000Z.tar.gz    # sobrescreve com o tar; do espelho, só o que falta
files-backup.sh restore-history 20261227T030000Z         # traz de volta o que o backup desse horário removeu ou substituiu
files-backup.sh backup                                   # roda um backup agora
```

O `<ts>` do `restore-history` é o horário que aparece nos nomes dos tars do `list`. Ele sobrescreve os arquivos em `/data` com as versões dessa execução.

Reinicie o serviço depois de restaurar `rsa_key*` ou `config.json`.

### Conferir o backup no seu computador

Com um `.env` preenchido, restaure só o banco em um arquivo local:

```sh
docker build -t vw .
docker run --rm --env-file .env -v "$PWD/restore:/out" \
  --entrypoint litestream vw restore -integrity-check full -o /out/db.sqlite3 /data/db.sqlite3
```

Não suba o container completo com o mesmo bucket enquanto a produção estiver no ar: seriam dois escritores. Apague a pasta `restore/` depois.

## Voltar para a versão anterior

**Limite dos backups de arquivos:** uma imagem anterior ao espelho incremental restaura só `rsa_key*` e `config.json` dos backups novos. O espelho `attachments/` continua no bucket, mas ela não o restaura; volte a uma imagem atual para recuperá-lo.

Uma versão nova pode migrar o banco, e a antiga pode não abrir o banco migrado. Por isso, volte o código **e** o banco:

1. Anote o horário (UTC) do deploy da atualização, em **Deployments** no Railway, e escolha um instante um pouco antes dele. **Tudo o que foi salvo depois se perde**; exporte os cofres antes, se conseguir.
2. No `.github/dependabot.yml`, dentro do item `docker`, ignore a versão problemática. Sem isso o PR volta, e um patch seria mesclado de novo:

   ```yaml
       ignore:
         - dependency-name: vaultwarden/server
           versions: ["X.Y.Z"]
   ```

3. Em um branch `revert/<descricao>`, reverta o commit da atualização (`git revert --no-commit <sha>`), inclua o passo 2, faça o commit como `revert: roll back vaultwarden` e abra o PR. O `git revert` sem `--no-commit` gera uma mensagem que o `pr-checks` recusa.
4. Quando o deploy da versão antiga terminar (ou falhar), defina `RESTORE_TIMESTAMP` com o instante escolhido.
5. Depois de validar, remova `RESTORE_TIMESTAMP`.

Contas criadas ou migradas para a criptografia V2 (Vaultwarden 1.38) não voltam para V1 e exigem clientes 2026.10.1 ou mais novos.

## Imagem no GHCR

Cada versão publicada pelo semantic-release também vira uma imagem `linux/amd64` e `linux/arm64`, com as tags `X.Y.Z`, `X.Y`, `X` e `latest`:

```sh
docker pull ghcr.io/diaszano/vaultkeeper:latest
```

A versão é a deste repositório, não a do Vaultwarden. Cada imagem sai com SBOM e provenance, e os pacotes Alpine são atualizados no build. Ela **não** é escaneada: as versões mais recentes do rclone e do Litestream ainda têm CVEs HIGH em dependências Go, o que bloquearia todas as imagens. Pré-releases não geram imagem, e o Railway continua construindo pelo `Dockerfile`.

## Configurar o repositório no GitHub

Os workflows usam os de [Diaszano/workflows](https://github.com/Diaszano/workflows). O ruleset de branch **já está aplicado** a este repositório; siga estes passos em um fork, antes do primeiro PR, trocando `<owner>/<repo>`:

1. Instale o app de release no repositório e cadastre a variável `RELEASE_APP_ID` e o secret `RELEASE_APP_PRIVATE_KEY`.
2. Cadastre os dois também nos secrets do Dependabot:

   ```sh
   gh secret set RELEASE_APP_PRIVATE_KEY --app dependabot -R <owner>/<repo> < key.pem
   gh secret set RELEASE_APP_ID --app dependabot -R <owner>/<repo> --body "<client id>"
   ```

3. Em um clone de `Diaszano/workflows`, aplique o padrão: `scripts/github-standard.sh <owner>/<repo>`.

**Não pule o passo 3.** O merge automático espera os checks obrigatórios do ruleset. Sem eles, um PR de patch pode entrar sem teste.

| Workflow | O que faz |
|---|---|
| `ci.yml` | `pr-checks` (branch, título e commits) e `quality` (`mise run ci`) |
| `release.yml` | semantic-release depois do CI na `main` (ou pré-release) e a imagem no GHCR |
| `auto-merge.yml` | merge dos patches do Dependabot |
| `security.yml` | Gitleaks e dependency review |
| `mise-tools.yml` | PR semanal com as ferramentas do `mise.toml`, mesclado sozinho |

## Desenvolvimento

Com o [mise](https://mise.jdx.dev) e o Docker:

```sh
mise install        # ferramentas do mise.toml
mise run hooks      # instala os hooks do hk (uma vez por clone)
mise run ci         # tudo o que o CI roda
```

Os hooks: `pre-commit` (gitleaks e higiene de arquivos), `commit-msg` (Conventional Commits) e `pre-push` (`tests/smoke.sh`).

## Licença

Os arquivos deste repositório estão sob a [licença MIT](LICENSE). A imagem contém software com licenças próprias: [Vaultwarden](https://github.com/dani-garcia/vaultwarden) (AGPL-3.0), [Litestream](https://github.com/benbjohnson/litestream) (Apache-2.0) e [rclone](https://github.com/rclone/rclone) (MIT).
