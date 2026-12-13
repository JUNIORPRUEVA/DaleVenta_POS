# FullPOS Cloud Environments

Last audited: 2026-09-02.

Do not store secrets in this document. Secret-bearing files exist locally; report only their paths and purpose, never their values.

Recovery technical closure (local candidate, 2026-12-12):
`RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED` is a non-secret feature flag. Absent,
empty or any value other than exact `true` disables new automatic negative
closures. Positive confirmation remains available. Enabling it requires all
backend instances to enforce the shared sale-request registration lock/guard.
Each source case also requires an explicit supported client-capability event;
the flag does not force old client journals to adopt an unknown status.
Disabling the flag pauses new closures, but existing closed identities remain
blocked. No real environment file or production value was edited in this task.

Global release administration (2026-12-10 candidate):
`APP_RELEASE_PUBLISHER_USER_IDS` is a comma-separated list of authenticated
FullPOS user IDs authorized by the platform owner. JWT and ADMIN remain required.
An absent/empty/malformed list or a wildcard grants no publisher access. This
does not restrict the public update manifest/download or installation by clients.
Before rollout, confirm the owner's account and prepare its exact ID explicitly;
do not infer it from a company administrator, email domain, request header or
client payload. No production identity or configuration is changed by this code.

## Environment Files Observed

- Root `.env`: present locally, contains real backend/service configuration and secrets.
- `apps/api/.env`: present locally, ignored, contains API configuration.
- `apps/api/.env.docker`: present locally, ignored, used by API Docker Compose.
- `apps/api/.env.uat.local`: present locally, ignored, used by local UAT scripts.
- `apps/api/.env.example`, `.env.docker.example`, `.env.staging.example`, `.env.uat.local.example`: templates.
- `apps/fulltech_app/.env`: present locally, app runtime/build configuration.
- `apps/fulltech_app/.env.example` and `apps/fulltech_app/assets/.env.example`: templates/fallback examples.
- Codemagic workflow creates app `.env` during CI from environment variables.

## Local / Development

ECF numbering isolation (2026-11-13): after an explicitly authorized manual
production operation, migrations0400/0500/0600 are applied with original
checksums. The earlier local-only restriction is superseded by the reviewed
production evidence in ecf/ECF_PREDEPLOY_AUDIT_2026-11-13.md. No application
deployment is implied by the database migration. Production range metadata must not be copied to TEST merely because
both API keys exist. Any further shared rollout requires its own target review,
backup and explicit authorization. See
[implementation evidence](ecf/ECF_ENVIRONMENT_NUMBERING_2026-11-13.md).

DOSA's company dispatch now selects TEST/PRODUCTION from the authenticated
company's `ecf_company_configurations.environment`, using only that company's
credential for that environment. `DOSA_EMISSION_ENVIRONMENT` remains a legacy
setting for standalone clients/probes and startup validation; it does not route
company dispatch or pending selection. `DOSA_EMISSION_ENABLED` remains a server
kill switch. Production additionally requires `DOSA_PRODUCTION_EMISSION_ENABLED`,
company `productionEnabled` and `PRODUCTION_READY`. The explicit company
activation and commercial preparation additionally require
`DOSA_CONFIRMED_DGII_OUTCOMES_ENABLED=true`. Activation verifies the company's
own active production credential and unresolved TEST results, and does not send
invoices. These source changes alter none of the deployed flags or company data.
The TEST closure correction allows verified DOSA outcomes for authorized SANDBOX
dispatches while both production permissions remain false. It keeps the emission
kill switch, company/environment checks and full receipt/QR validation. It does
not promote existing historical reviews or change company environments.

Identical-request recovery uses at most three immediate HTTP calls in the original
dispatch, with a fresh company/credential check and audit before each repetition.
A later authorized verification after an expired persisted lease uses one call,
the exact original identity and current company/environment authorization. No
number is allocated by recovery; missing historical proof blocks replay. It adds
no environment flag, credential or migration. Standalone clients/probes without
the dispatch audit hook keep their single-call behavior. Validation uses only
disposable local PostgreSQL and localhost HTTP providers; it performs no external
emission or deployed configuration change. The authorized production rollout of0400/0500/0600 is complete; automatic
migration execution remains disabled. This does not deploy the new application.

Purpose:

- Developer implementation and local validation.

Identification:

- Local shell, Flutter runs, API `start:dev`, local `.env` files.
- API default port is `4000`.

Backend/API target:

- Depends on `.env`; must be verified before running commands.

Database target:

- `DATABASE_URL` controls target. Treat any remote host or production-like database name as protected.

Allowed operations:

- Static analysis and tests.
- Local Flutter run/build.
- Local API dev server.
- Local-only migrations only after confirming the database is disposable/development.

Forbidden operations:

- Seeds, purges, destructive repairs, or migrations against production/shared DB without explicit authorization.
- Printing env values or secrets.

Migration policy:

- `npm run api:migrate:dev` may create/apply migrations; verify database target first.

Seed policy:

- `npm run api:seed` is forbidden unless explicitly authorized and target is confirmed non-production.

## Windows Desktop Local Storage

Official installed Release layout:

- Product root: `C:\Program Files\DaleVentas POS`
- Runtime app files: `C:\Program Files\DaleVentas POS\app`
- Local databases: `C:\Program Files\DaleVentas POS\databases`
- App-owned media cache: `C:\Program Files\DaleVentas POS\media_cache`
- Reserved logs/config folders: `C:\Program Files\DaleVentas POS\logs` and `C:\Program Files\DaleVentas POS\config`

The installer must grant standard users modify permissions only on mutable folders
(`databases`, `media_cache`, `logs`, `config`) and preserve those folders on uninstall.
Legacy local databases are copied into the official `databases` folder when
the target database file does not already exist. Legacy locations are not deleted
by migration.

The POS client no longer creates, imports or restores enterprise backups, and no
longer resolves a local `backups` folder; backups are a server-side/FULLTECH
responsibility only. The on-device SQLite database, offline mode and sync queue
are unaffected. Server-side backup ownership, manifest validation, restore
blocking rules, automatic retention, manual-backup preservation, and staging
cleanup are documented in `docs/BACKUP_RESTORE_RETENTION.md`. The backend
authority boundary, `.dvbackup` target format, server-side responsibilities, and
restore gate are documented in `docs/BACKUP_ARCHITECTURE.md`.

## Local UAT

Purpose:

- Controlled local acceptance testing with a separate local PostgreSQL database.

Identification:

- `APP_ENV=uat`
- `UAT_LOCAL_ONLY=true`
- Expected DB name: `daleventa_uat_local`
- Scripts under `scripts/uat`.

Backend/API target:

- `http://127.0.0.1:4000` by default.

Database target:

- Local Docker PostgreSQL bound to localhost, default port `55432`, database `daleventa_uat_local`.

Allowed operations:

- UAT startup through scripts after safety checks.
- Local UAT data setup if explicitly part of UAT workflow.

Forbidden operations:

- Connecting local UAT scripts to remote production infrastructure.
- Using protected database names.

Migration policy:

- Use only the local UAT migration/sync approach documented in scripts and examples.

Seed policy:

- Default `RUN_SEED=false`. UAT seeding requires explicit task authorization.

Safety controls:

- `apps/api/src/common/uat-safety.ts` refuses protected database names, wrong DB names, and remote hosts in local UAT mode.

## QA / UAT / Staging

Purpose:

- Shared validation before production.

Identification:

- `apps/api/.env.staging.example` shows `NODE_ENV=staging` and a staging database pattern.
- Server UAT mode is supported in safety code with `UAT_SERVER_MODE=true`.

Backend/API target:

- OWNER VALIDATION REQUIRED for the current shared staging/UAT URLs.

Database target:

- Staging/UAT database only; never production. Documented example uses a staging database name pattern.

Allowed operations:

- Smoke tests, functional QA, visual QA, non-destructive validation.

Forbidden operations:

- Destructive data changes unless the environment is disposable and explicitly approved.
- Production seeds/migrations through staging commands.

Migration policy:

- Shared staging/UAT migrations require explicit authorization and backup/checkpoint policy.

Seed policy:

- No automatic seed unless explicitly approved for that environment.

## Production

Purpose:

- Real customers, companies, inventory, sales, fiscal, cash, payroll, service, and media data.

Identification:

- Production Docker/EasyPanel configs, `NODE_ENV=production`, production API domains, production database URLs, Codemagic production app env creation.

Backend/API target:

- DaleVentas / FullPOS Cloud production API:
  `https://daleventapos-backend.gcdndd.easypanel.host`.
- FullPOS Owner is a separate product and uses
  `https://ventas-fullpos-backend.gcdndd.easypanel.host`; DaleVentas clients
  must never target that host.

Database target:

- Production PostgreSQL. Described only at a high level; secrets must remain in environment managers.

Allowed operations:

- Read-only inspection of code/config templates.
- Deployment only when explicitly requested and after release checklist.
- Non-destructive production smoke tests only when explicitly authorized.

Forbidden operations:

- No production seed.
- No destructive production database operation.
- No unapproved production migration.
- No production data deletion.
- No destructive business-data testing.
- No production config or credential changes without explicit authorization.

Migration policy:

- Protected by default. `prisma migrate deploy` may run during API production startup, so release work must verify flags and migration state before deployment.

Seed policy:

- Production seed is forbidden by default. `RUN_SEED=true` must not be enabled casually.

Deployment policy:

- Do not deploy during ordinary development tasks. Follow `docs/RELEASE.md`.
- The combined public website/POS recipe is `Dockerfile.public-web` with root
  context. Astro destinations compile as `/api` and `/home`; Flutter runtime env
  injection remains unchanged. Preserve the DaleVentas upstream, DOSA build
  arguments and migration/seed flags.
- Public-web QA uses a dedicated `fullpos-astro-qa-db` container, bound only to
  `127.0.0.1:55474`, database `daleventa_uat_local`; API `127.0.0.1:4017`.
  Never use production credentials or customer records for this validation.

## Data Safety Rules

The PR41 correction pins the API Docker builder/runner and API CI to
Node22.23.4 LTS. Local development also permits Node24 LTS via the API engine
constraint. CI PostgreSQL uses the existing exact local e-CF allowlist target
127.0.0.1:55500/fullpos_ecf_ephemeral_test. Its fiscal regression fixtures are
synthetic; their in-process flags never change a shared or production setting.
These corrections require no new migration or production configuration change.

The DOSA confirmed-result recorder is OFF unless the server operator explicitly
sets `DOSA_CONFIRMED_DGII_OUTCOMES_ENABLED=true`. It does not enable emission,
production credentials, company certification or production authorization; all
existing gates still apply. Migration `20261113060000_ecf_public_print_stamp`
must precede this API version. It was applied manually to the verified DaleVentas
production database on2026-11-13, after backup restoration rehearsals. Shared
configuration and application deployment retain their separate release gates.
This recorder handles correlated synchronous HTTP 200 accepted results only.
It does not resolve a timeout or promote a 202 pending response.

- Always identify the active environment before database, seed, migration, purge, repair, or deployment work.
- Treat unknown environment as production-risk until proven otherwise.
- Do not expose secrets in logs, docs, reports, screenshots, or final answers.
- Preserve tenant isolation and company ownership.
- For DaleVentas clients, reject `ventas-fullpos-backend.gcdndd.easypanel.host`
  as a wrong-product backend.
- Back up or checkpoint before approved shared-environment changes.

## Guardian CRM integration (2026-11-27)

Guardian's private outbox requires `GUARDIAN_OUTBOX_DIR` on a persistent, writable
volume outside public uploads. Use one writer per directory; worker processes use
a separate subdirectory. An ephemeral container filesystem cannot guarantee
retention across container replacement. No production configuration was changed.

The CRM needs `GUARDIAN_API_BASE_URL` and `GUARDIAN_PLATFORM_TOKEN` (or `_FILE`).
FullPOS can use `GUARDIAN_AI_PROVIDER=crm`, `GUARDIAN_CRM_BASE_URL` and
`GUARDIAN_CRM_BRIDGE_TOKEN` (or `_FILE`); the CRM receives the same service secret.
This is not the vendor AI key: the CRM reuses its existing encrypted AI account.
TLS is mandatory except for loopback tests. Preserve company opt-in, enrollment
allowlists, licensing rules and the existing Guardian notification credentials.
Before rollout, verify backend switches, worker heartbeats, persistent volume,
approved company enrollment and an explicitly authorized real delivery receipt.
