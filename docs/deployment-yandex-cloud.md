# Yandex Cloud Deployment (retired)

> Деплой `ion-gift-card` в Yandex Cloud выведен из эксплуатации 7 ноября 2026 года.
> Workflow `release.yml`, `release-polling-vm.yml` и скрипт создания VM удалены.
> Инструкция ниже сохранена как история прежней инфраструктуры и не описывает действующий деплой.

Новая согласованная архитектура: [production на одной VM с GHCR, GitHub Actions и Cloud.ru S3](production-deployment-ru.md). Она ещё не реализована и не возобновляет описанный ниже деплой.

## Результат очистки 7 ноября 2026 года

Очистка ограничена репозиторием `ekinchin/ion-gift-cards` и его ресурсами в каталоге
`b1go665h216k0jab3eh2`. Общий каталог и облако сохранены.

Удалены:

- Оба workflow деплоя и скрипт создания polling VM.
- Окружения GitHub `production` и `preprod` со всеми 30 переменными. Секретов GitHub,
  артефактов Actions и кэшей на момент проверки не было.
- Registry `crpn187h017ln92d2iav` и все 181 Docker image проекта.
- Два бакета QR Mini App, включая их содержимое.
- Оба Lockbox-секрета production/preprod с отключением защиты от удаления.
- Сеть `ion-gift-card-net`, её подсеть, таблица маршрутизации, NAT gateway и default security group.
- Сервисные аккаунты `ion-gift-card-ci` и `ion-gift-card-runtime`, две OIDC-привязки,
  федерация `github-actions-ion-gift-card` и 15 назначений ролей на каталог.

Повторная инвентаризация подтвердила отсутствие перечисленных ресурсов. VM, дисков,
снимков, Serverless Containers и работающего PostgreSQL-кластера уже не было перед очисткой.
Бакеты, сервисные аккаунты, DNS-зона, сертификаты и default network других проектов сохранены.

Остатки и ограничения проверки:

- PostgreSQL `ion-gift-card-pg` (`c9qhuqp694h30m56bkr8`) удалён 3 ноября 2026 года.
  Остались 10 автоматических резервных копий. В настройках кластера был срок хранения
  семь дней; ожидаемое окончание хранения — 10 ноября. После удаления кластера
  [Yandex хранит копии бесплатно и удаляет автоматически](https://yandex.cloud/ru/docs/managed-postgresql/concepts/backup).
  Вручную удалить их нельзя.
- Проверить и удалить исторические лог-группы не удалось: CLI Cloud Logging возвращает
  `Unavailable`, REST API — HTTP 503. Веб-интерфейс Monium требует отдельного входа.
  [Yandex сообщает о недоступности старого API](https://yandex.cloud/en/docs/logging/migration-to-monium).
  Общий Monium-проект каталога не удалялся, поскольку каталог используют другие сервисы.

## Архив прежнего деплоя

Production runs the API as a Yandex Serverless Container and the Telegram bot as a long-polling container on a Yandex Compute Cloud VM created with Container Solution. Release images are stored in Yandex Container Registry, PostgreSQL runs in Yandex Managed Service for PostgreSQL, and application secrets are stored in Yandex Lockbox.

This document reflects the current `.github/workflows/release-polling-vm.yml`. The old webhook workflow remains in `.github/workflows/release.yml`, but it is disabled for automatic tag releases and can only be started manually with `workflow_dispatch`.

## Current Release Architecture

The release workflow:

- starts on tags matching `v*.*.*`;
- requests a GitHub OIDC token with `permissions.id-token: write`;
- exchanges that token for a short-lived Yandex Cloud IAM token through `yc-actions/yc-iam-token-fed`;
- installs and configures the Yandex Cloud CLI;
- reads release secrets from Lockbox into masked GitHub Actions environment values;
- uploads the static QR Mini App HTML to Yandex Object Storage;
- logs in to Yandex Container Registry;
- builds and pushes API, bot polling, and migrations images;
- runs migrations from the GitHub Actions runner using the migrations image;
- deploys the API Serverless Container revision;
- creates or updates the Compute Cloud VM that runs the long-polling bot container;
- deletes the Telegram webhook so `getUpdates`/long polling can receive updates;
- resets the persistent Telegram menu button to the default state so QR scanning appears only in contextual inline buttons.

Important network constraint: migrations currently run from a GitHub-hosted runner. For the first deployment, Managed PostgreSQL must be reachable from GitHub Actions, for example through a public endpoint. A stricter production setup should run migrations inside Yandex Cloud/VPC and add `revision-network-id` to the Serverless Container deployments.

## Infrastructure

Required Yandex Cloud resources:

- VPC network and subnet.
- Managed PostgreSQL database.
- Container Registry.
- Object Storage bucket for the static QR Mini App HTML.
- Lockbox secret with runtime configuration keys.
- Workload Identity Federation for GitHub Actions.
- CI service account for GitHub Actions deployments.
- Runtime service account for Serverless Container revisions.
- API Serverless Container.
- Compute Cloud VM for the long-polling bot.

Use the VPC `network-id` that owns the PostgreSQL subnet. If the subnet is not in a network named `default`, using `--network-name default` during PostgreSQL creation can fail with `subnet "<subnet_id>" not found`; use `--network-id` instead.

The CI service account must be able to exchange the GitHub OIDC token for a Yandex Cloud IAM token, read Lockbox payloads for release steps, upload the QR Mini App HTML to Object Storage, resolve Lockbox secret metadata during `revision-secrets` deployment, push Container Registry images, use the VPC network, deploy Serverless Container revisions, and recreate the Compute VM that runs the bot. The runtime service account must be able to pull images, read Lockbox payloads, and use the VPC network.

## Runtime Configuration

Lockbox secret keys:

```text
DB_HOST
DB_PORT
DB_NAME
DB_USER
DB_PASSWORD
TELEGRAM_BOT_TOKEN
TELEGRAM_ID_HMAC_SECRET
TELEGRAM_WEBHOOK_SECRET
WEB_APP_URL
```

`WEB_APP_URL` must point to the static QR Mini App HTML in Object Storage:

```text
https://storage.yandexcloud.net/<qr_mini_app_bucket>/qr.html
```

`TELEGRAM_WEBHOOK_SECRET` is only required by the old manual webhook workflow. It is generated by us, not by Telegram or Yandex Cloud:

```bash
openssl rand -hex 32
```

The same value must be stored in Lockbox and used when Telegram webhook is registered by `.github/workflows/release.yml`. The current polling workflow does not call `setWebhook`.

`TELEGRAM_ID_HMAC_SECRET` is required by active Telegram runtime and by the release backfill step that converts existing Telegram identifiers to deterministic lookup hashes. Generate it separately and store only the value in Lockbox:

```bash
openssl rand -hex 32
```

Do not commit or print this value. A later cleanup migration may remove raw Telegram identifier columns only after the backfill has been verified.

The API container receives:

```text
API_HOST=0.0.0.0
DB_SSL=true
DB_POOL_MIN=0
DB_POOL_MAX=2
```

The bot polling VM container receives:

```text
TELEGRAM_MODE=polling
DB_SSL=true
DB_POOL_MIN=0
DB_POOL_MAX=2
```

The API revision is attached to the VPC network identified by `YC_NETWORK_ID` so it can reach Managed PostgreSQL through the cloud network. The bot VM is attached to `YC_SUBNET_ID`; it needs outbound access to Container Registry, Lockbox, and Telegram API, but it does not need inbound public access for polling. Prefer subnet egress through a VPC NAT gateway and set `YC_BOT_VM_PUBLIC_NAT=false`. If no subnet egress NAT is configured, leave `YC_BOT_VM_PUBLIC_NAT=true` so the VM receives a public NAT address.

The bot VM does not receive DB or Telegram secrets through Compute metadata. The workflow writes only `user-data` with the image tag and Lockbox secret id. On boot, a systemd unit reads Lockbox through the VM service account, writes a root-only env file, logs in to Container Registry with the VM IAM token, and starts the polling container with `docker run --restart always`.

Yandex Serverless Containers supplies `PORT`; do not set `API_PORT` in production.

The API Serverless Container must have `serverless.containers.invoker` granted to unauthenticated users. This is configured once on the container resource, not during every revision deploy, so the CI service account does not need access-binding administration permissions. The polling bot VM does not need a public HTTP endpoint.

## QR Mini App Object Storage

Create a dedicated small public bucket before creating the Lockbox secret, because `WEB_APP_URL` must point to the final object URL:

```bash
yc storage bucket create ion-gift-card-qr-mini-app-<suffix> \
  --max-size 10485760 \
  --public-read
```

The CI service account needs permission to upload the object during release, for example `storage.editor` scoped to the folder or to this bucket.

Store this bucket name in GitHub Actions:

```bash
gh variable set YC_QR_MINI_APP_BUCKET \
  --env production \
  --body ion-gift-card-qr-mini-app-<suffix>
```

Set the Lockbox `WEB_APP_URL` value to:

```text
https://storage.yandexcloud.net/ion-gift-card-qr-mini-app-<suffix>/qr.html
```

The release workflow uploads `src/api/qr-mini-app.html` to `s3://$YC_QR_MINI_APP_BUCKET/qr.html` and then verifies that Lockbox `WEB_APP_URL` matches that Object Storage URL.

## GitHub Variables

The workflow uses GitHub repository or `production` environment variables for non-secret deployment identifiers:

```text
YC_CI_SA_ID
YC_FOLDER_ID
YC_REGISTRY_ID
YC_RUNTIME_SA_ID
YC_API_CONTAINER_NAME
YC_LOCKBOX_SECRET_ID
YC_QR_MINI_APP_BUCKET
YC_NETWORK_ID
YC_SUBNET_ID
```

Optional variables:

```text
DB_SSL
DB_POOL_MIN
DB_POOL_MAX
YC_BOT_VM_NAME
YC_ZONE
YC_BOT_VM_CORES
YC_BOT_VM_MEMORY
YC_BOT_VM_CORE_FRACTION
YC_BOT_VM_DISK_SIZE
YC_BOT_VM_DISK_TYPE
YC_BOT_VM_PLATFORM
YC_BOT_VM_PUBLIC_NAT
```

These values are identifiers and release settings. Application secrets stay in Lockbox.
If `YC_ZONE` is omitted, the polling VM deploy script derives it from `YC_SUBNET_ID`.

Default bot VM sizing used by the workflow:

```text
YC_BOT_VM_CORES=2
YC_BOT_VM_MEMORY=2
YC_BOT_VM_CORE_FRACTION=20
YC_BOT_VM_DISK_SIZE=16
YC_BOT_VM_DISK_TYPE=network-hdd
YC_BOT_VM_PLATFORM=standard-v3
```

## GitHub Secrets

No GitHub secrets are required by the current workflow when federation is configured correctly.

Do not add long-lived `YC_SA_JSON_CREDENTIALS` for this workflow. The workflow uses GitHub OIDC and short-lived Yandex Cloud IAM tokens instead.

## Yandex Cloud Authentication

The workflow must have:

```yaml
permissions:
  contents: read
  id-token: write
```

It obtains an IAM token through:

```yaml
- name: Get Yandex Cloud IAM token
  id: iam-token
  uses: docker://ghcr.io/yc-actions/yc-iam-token-fed:1.0.0
  with:
    yc-sa-id: ${{ vars.YC_CI_SA_ID }}
```

Yandex Cloud actions receive this token through `yc-iam-token`:

```yaml
- name: Login to Yandex Cloud Container Registry
  uses: yc-actions/yc-cr-login@v3
  with:
    yc-iam-token: ${{ steps.iam-token.outputs.token }}
```

Yandex Cloud CLI commands receive the same IAM token through `YC_IAM_TOKEN`:

```yaml
- name: Read release secrets from Lockbox
  env:
    YC_IAM_TOKEN: ${{ steps.iam-token.outputs.token }}
    YC_LOCKBOX_SECRET_ID: ${{ vars.YC_LOCKBOX_SECRET_ID }}
  run: yc lockbox payload get --id "$YC_LOCKBOX_SECRET_ID" --key DB_HOST
```

Do not pass this IAM token to `yc config set token`; that config property is for an OAuth token and causes the CLI to try creating a new IAM token from an invalid OAuth value.

Configure Yandex Cloud Workload Identity Federation so only this GitHub repository, and ideally only release tag refs, can impersonate the CI service account.

## Release Secrets Read From Lockbox

The release workflow reads the values needed by migrations and the polling bot:

```text
DB_HOST
DB_PORT
DB_NAME
DB_USER
DB_PASSWORD
TELEGRAM_BOT_TOKEN
TELEGRAM_ID_HMAC_SECRET
WEB_APP_URL
```

The workflow masks each value and writes it to `$GITHUB_ENV` for later steps. The API revision receives database and Telegram identity HMAC secrets through `revision-secrets`; the VM reads its runtime secrets directly from Lockbox during boot.

## Release Flow

Create and push a version tag:

```bash
git tag v1.2.3
git push origin v1.2.3
```

GitHub Actions then:

1. Runs `npm ci`, `npm run typecheck`, and `npm test`.
2. Exchanges the GitHub OIDC token for a short-lived Yandex Cloud IAM token.
3. Installs and configures the Yandex Cloud CLI.
4. Reads release secrets from Lockbox.
5. Uploads `src/api/qr-mini-app.html` to `s3://$YC_QR_MINI_APP_BUCKET/qr.html` with public read.
6. Verifies that Lockbox `WEB_APP_URL` points to `https://storage.yandexcloud.net/$YC_QR_MINI_APP_BUCKET/qr.html`.
7. Logs in to Yandex Container Registry.
8. Builds and pushes `ion-gift-card-api`, `ion-gift-card-bot-polling`, and `ion-gift-card-migrations` images tagged with the Git tag.
9. Runs the migrations image before deploying runtime revisions.
10. Runs `src/scripts/backfill-telegram-identity-hmac.ts` with `TELEGRAM_ID_HMAC_SECRET` from Lockbox before deploying runtime revisions.
10. Deploys the API Serverless Container revision with Lockbox-backed secrets and `YC_NETWORK_ID`.
11. Recreates the Compute VM for the long-polling bot. The bot is stateless; durable state stays in PostgreSQL.
12. Calls Telegram `deleteWebhook` with `drop_pending_updates=false`.
13. Resets the persistent Telegram menu button to the default state.

If checks, QR upload, image push, migrations, deployment, VM update, Telegram webhook deletion, or persistent menu reset fail, the workflow stops before later release steps. Rollback is done by redeploying a previous image tag as a new Serverless Container revision for the API and updating the bot VM container to a previous image tag; database rollback is not automatic.

## Post-Deploy Checks

Check health endpoints:

```bash
curl https://<api_container_url>/health
curl https://storage.yandexcloud.net/<qr_mini_app_bucket>/qr.html
```

Check that the old Telegram webhook is removed if the bot was previously deployed in webhook mode:

```bash
curl "https://api.telegram.org/bot<token>/getWebhookInfo"
```

Then send `/start` to the bot in Telegram.

## Hardening After First Deployment

- Close public PostgreSQL access after confirming runtime VPC access works.
- Move migrations into Yandex Cloud/VPC so GitHub runners do not connect to the database directly.
- Restrict federation conditions to this repository and release tag refs.
- Pin third-party actions/images by digest where supply-chain risk matters.

## Local Test Environment

Test is a local-only environment. It does not use Yandex Lockbox, Yandex runtime resources, or the production/preprod Telegram bot token. Create a dedicated Telegram bot through BotFather and put its token into local `.env.test`.

The local test stack uses Docker Compose and a PostgreSQL container:

```bash
cp .env.test.example .env.test
docker compose --env-file .env.test -f docker-compose.yml -f docker-compose.test.yml up -d postgres migrations api bot
```

Defaults:

```text
APP_ENV=test
DB_NAME=ion_gift_card_test
DB_SCHEMA=test
POSTGRES host port=5433
```

Use this environment for manual Telegram testing and local smoke checks before deploying to preprod.

## Preprod Environment

Preprod is deployed in Yandex Cloud. It uses separate runtime resources: Lockbox secret, Telegram bot token, API Serverless Container, polling bot VM, and QR Mini App Object Storage bucket. It shares the production PostgreSQL cluster only at the cluster level and uses a separate PostgreSQL database. Production uses `DB_NAME=ion_gift_card`; preprod uses `DB_NAME=ion_gift_card_preprod`. Both use `DB_SCHEMA=public`.

Before first preprod deploy, create the database in the existing cluster if that does not add separate billing:

```sql
CREATE DATABASE ion_gift_card_preprod;
```

GitHub environment `preprod` must define the same variables as `production`, but point to preprod runtime resources and set:

```text
APP_ENV=preprod
DB_SCHEMA=public
```

The preprod Lockbox secret must point to the preprod database:

```text
DB_NAME=ion_gift_card_preprod
```

If an extra database inside the existing Managed PostgreSQL cluster becomes separately billed, use the fallback model: `DB_NAME=ion_gift_card` and `DB_SCHEMA=preprod`.

## Feature Toggle Rollout

Feature flags live in `feature_flags`. Rollout order:

1. `off`
2. `allowlist`
3. `operators`
4. `all`

Allowlist values are Telegram user HMAC values, not raw Telegram ids. Use `off` as the production kill switch.
