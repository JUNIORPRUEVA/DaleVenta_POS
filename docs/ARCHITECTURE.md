# FullPOS Cloud Architecture

Checkout recovery continuity (local candidate, 2026-12-12): before deriving a new
sale payload for a POS ticket, the repository checks only an owned, idle blocked
journal with that ticket/device's current request identity. It reuses the recovery
repository and typed closure validation, with five-second receive timeouts and
automatic HTTP retries disabled for this foreground metadata check. It then
revalidates the authenticated owner and rereads the durable attempt revision.
A safe closure advances the identity; missing/invalid evidence cannot. Other
tickets require no recovery HTTP call. Public publisher submit signatures remain
compatible. This check does not resend the original financial operation or bypass
cash/session, fiscal, permission or offline requirements.

Automatic recovery follow-up (local candidate, 2026-12-12): authenticated
POST `/recovery/reviews/reconcile` checks at most 25 unresolved persisted cases
per page. ADMIN is scoped to its company; other users are restricted to their
own source actor. Cursor ownership is checked before reading the page. Explicit
UUID keyset comparison avoids skipping rows after the prior page becomes
resolved. Existing exact identity/actor/amount/session checks, transaction and
append-only events remain authoritative. Orphan sale cash movements count as
contradictory evidence, including for manual NOT_PERFORMED decisions.

The client publisher sweeps server cases even without source journals. It saves
cursor and timing per authenticated company/user, polls subsequent pages after
30 seconds and completed passes after 5 minutes, and persists server backoff.
The endpoint enforces a 15-second owner cooldown. Confirmations notify shared
review state; the recovery screen has one combined local/company batch action.
No background path creates/retries sales or declares absent operations unpaid.
Three-hour technical closure is implemented as a staged local candidate:
`RESOLVED_UNREGISTERED` is distinct from a declaration of no external payment.
The closure and POST /sales share a PostgreSQL transaction advisory lock by
company/request identity under READ COMMITTED. The closure rereads the case,
sale and related cash movement after acquiring that lock. A durable negative
case blocks delayed original invoice requests before financial writes. Explicit
administrative NOT_PERFORMED withdrawals use the same exclusion and guard.
Existing registered-sale receipts retain their idempotent replay behavior.

Automatic negative closure defaults OFF. It requires
`RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED=true`, at least three hours since the
server first stored the case, valid amount/identity, OPEN status and an
AUTO_CLOSE_CAPABLE event from the source user. Updated source clients opt in
through X-Recovery-Closure-Version:1 when submitting the unchanged snapshot.
Old cases can gain capability without changing their hash or identity. A new
administrator cannot implicitly opt old source clients in through a sweep.
Contradictory/mismatched evidence and escalated cases stay protected.

The client validates typed closure evidence, archives the full original journal,
preserves its evidence against a late rejection and advances only the matching
ticket/device attempt revision. A later user-authorized checkout receives a new
request identity; the background process never retries the financial operation.
Already synced offline receipts cannot be downgraded by a late negative result.
Reviewed unregistered offline estimates are excluded from real sales totals.
Sweep pages stop between records after an eight-second budget and resume from
the last processed identity. See `docs/audits/RECOVERY_REQUEST_CLOSURE_PLAN_20261212.md`.

Outbound fiscal representation (local candidate, 2026-12-12): provider mappers
use at most four unit-price decimals and require the transmitted quantity/price
to reproduce the frozen cent amount. DOSA emits gross item amounts and documented
discount adjustments grouped by tax indicator. New checkout snapshot v1 retains
commercial gross discounts in Sale; the fiscal adapter first validates those
amounts and expresses tax-inclusive discounts net of ITBIS, without inflating
the original fiscal price. Legacy NULL snapshots retain their representation.
Declared total ITBIS stays frozen. New sale snapshots carry optional per-line
taxAmount evidence derived only from persisted SaleItem amounts. When present,
evidence must cover every line, sum exactly to the declared ITBIS and reconcile
within one cent per rate; exempt/zero-rate lines cannot carry tax. Both provider
mappers and the validator share this rule. Legacy snapshots without this evidence
retain their prior global one-cent limit. Full credit notes preserve the original
tax evidence. Partial financial returns use a shared cumulative monetary allocator,
under the original-sale lock, reading prior quantities and amounts in the same
transaction. Per-rate tax allocation preserves the original group total and a
coherent remaining balance. Linked E34 notes read the immutable refund rows through
an internal-only refund identity, scoped to company and original sale. Source item
IDs map rows independently of tied timestamps; those IDs never enter provider JSON.
Partial notes represent the exact credited net amount at contractual precision;
they do not invent rounding discounts. Quantity-only zero-amount returns retain
their ledger record without trying to prepare a forbidden zero-amount E34.
Only typed fiscal validation errors inside the atomic sale preparation become
HTTP400 rejections; unexpected and post-commit failures remain protected. The outbound
barrier validates precision, item products, adjustment shape and per-rate totals.
Local unrepresentable prices return HTTP400 after sale-transaction rollback,
so clients predating the new code do not retain a false uncertain charge.
Transport failures and post-commit fiscal uncertainty keep their protections.
No existing fiscal document/request is rewritten and no migration is added by
this delta. Evidence: docs/audits/FISCAL_OUTBOUND_FIX_20261212.md.
Refund follow-up evidence: docs/audits/PARTIAL_REFUND_FIX_20261212.md.

Updater recovery candidate (2026-12-04): /desktop-updates/check is an exact GET-only
NGINX route to the existing public manifest handler through Docker service DNS.
It strips request credentials/body and is not a general backend proxy. Desktop
fallback is fixed to the owned HTTPS host and only attached to the official
production API; main API/authentication and all existing proxy routes are unchanged.
See docs/audits/UPDATER_RECOVERY_20261204.md for validation and rollout gates.

Local release-signal candidate (2026-12-10): AppUpdatesService emits only public
release identity after the publication transaction commits. Existing Socket.IO
authentication/rooms deliver the hint; no download URL, credential or company data
is broadcast. The Windows bridge validates the event and lets the updater fetch
its existing public manifest. Quiet resume checks, reconnect catch-up and a
six-hour foreground safety timer replace frequent successful lifecycle checks;
transient recovery remains bounded. Guardian uses its existing unique alert key
and evidence table to group repeated low-severity updater network alerts without
schema changes. Grouped evidence prevents recovery scans starving urgent alerts.
These changes have no authority over sales, fiscal, auth or license data.

Last audited: 2026-09-02.

## High-Level Architecture

Checkout replay evidence (2026-12-12, local candidate, not deployed): new sales
store `Sale.initialRequestSnapshot` as nullable JSONB, written atomically with
the sale. Version 1 retains the original quotation reference, normalized initial
payment, general-discount basis/effective value and original-price signatures.
Confirmed tenant-scoped request lookup precedes mutable quotation lookup;
credit collections never replace this initial evidence. Legacy NULL snapshots
use existing sale fields and subtract the credit-payment ledger from cumulative
payments. A deleted legacy quotation reference cannot be reconstructed; replay
only returns the existing sale and grants no new write authority. Invalid,
non-NULL snapshot versions fail closed with a typed conflict. The additive
`20261212170000_sale_initial_request_snapshot` migration must precede deployment
of this backend. It has only been applied to disposable local PostgreSQL; no
historical backfill, shared migration or production rollout has been performed.

FullPOS Cloud contains the operational apps and a public static website:

- `apps/fulltech_app`: Flutter application for Android, iOS, Web/PWA, and Windows.
- `apps/api`: NestJS API using Prisma and PostgreSQL.
- `website`: Astro static public site, login and two-step business registration.
  `Dockerfile.public-web` publishes it alongside Flutter under the same origin.
  Astro serves public routes; Flutter retains operational URLs and `/home`
  through `pos.html`. `/api` keeps the existing backend proxy. Auth uses the
  existing API and a two-minute single-use handoff ticket; no separate user or
  tenant store is introduced. Registration creates account and company together
  only after step two. The form creates the handoff directly; `/preparando`
  remains for compatibility. Flutter opens the activation welcome and panel;
  the small HTML bootstrap cover is removed on `flutter-first-frame`, so the
  existing Flutter SplashScreen owns company/session loading and its recovery
  actions. Astro login keeps its busy submit button without a second full-screen
  handoff cover; ticket creation and consumption are unchanged.
  PWA updates wait for the first frame before activating/reloading. An incoming
  handoff clears the previous local identity and verifies the stored new
  user/company/token; failure opens public login with an explicit recovery
  notice before runApp, without replaying the ticket or registration.
  company/fiscal setup remains available through its real configuration routes.
  The old questionnaire is retired from routing (`/onboarding` redirects to
  `/home`). Legacy status fields remain for old clients; the new progress is
  derived from activation data, not from an invented completion flag.
  Windows offers a compact registration link that opens the public Astro form
  in the external browser. Native Android/iOS phones instead explain that an
  existing account is required; their login has no registration or exit link.
  The Flutter `/register` route returns to login; native account creation is
  disabled by the shared policy. Web and Windows keep their existing entry flow.

```text
Flutter app / PWA / Windows
  -> Dio API client, auth interceptors, route guards
  -> NestJS API
    -> Guards, controllers, services, modules
    -> Prisma Client
    -> PostgreSQL
    -> uploads volume and/or R2-compatible object storage
    -> optional Redis
    -> realtime Socket.IO catalog relay
```

## Repository Structure

Shared-ticket checkout (2026-12-10, local candidate): `POST /sales` accepts the
company-scoped `posTicketId`; a nullable unique `(companyId, posTicketId)` on
Sale prevents two devices settling the same ticket. Confirmed request replays
are checked before requiring updated POS metadata. Sale, stock, numbering and
the shared-ticket tombstone commit together. Historical NULL identities are
not inferred or backfilled. Known local fiscal-preparation rejection is
distinct from an uncertain dispatch after commit. See
`docs/audits/SHARED_TICKET_CHECKOUT_PLAN_20261210.md` for evidence and rollout gates.

Ticket retry identity (2026-11-27): revision zero retains the original POS
request hash. A subsequent revision is derived from the same company, user,
device and ticket only across archived RESOLVED_NOT_PERFORMED reviews carrying
their confirmed review ID. The revision is local queue metadata; it changes no
API payload contract or database schema. SQLite reservation remains atomic for
double submission. A timeout on the new revision keeps that same revision
blocked across restarts; registered or money-received archives are not bypassed.

POS recovery identity (2026-11-20): the editor passes its persisted ticket ID
to the sales repository. The repository derives a stable SHA-256 request ID
from company, original user, persistent device identity and ticket. The local
outbox stores the ticket reference before the financial POST. The duplicate
guard always blocks the same request; equal cart contents can pass for two
different verified ticket references. Legacy attempts without that evidence
retain their conservative same-cart guard. Recovery transfers items to a new
editor ticket after restoring existing tickets, preserves them, and never
copies the original request/payment/fiscal number. Server amount/tenant/shift,
licensing and inventory validations remain authoritative.

Recovery case delivery (2026-11-20): the bootstrap runs an owned-scope
administrative publisher on startup, reconnect and the existing periodic tick.
It sends only allowlisted summaries of blocked sales/cash operations through
the existing idempotent review endpoint. Source cashiers cannot read company
cases or decide them. Polling the same snapshot receives the administrator's
decision; local comparison-and-update prevents delayed responses from reviving
closed rows or overwriting newer evidence. Durable per-scope checkpoints respect
Retry-After and retain permanent validation failures until their snapshot changes.
Nothing replays a financial operation or reads another user's local queue.

### Cash opening connection and recovery

Cash opening connection boundary (2026-12-01): CashRepository makes an uncached,
read-only health preflight before selecting online versus authorized offline
opening. Normal opening sends the existing amount/note/clientSessionId contract,
without cached offline receipt or client opening time. Offline opening journals
the original signed receipt, device, owner and timestamp before queueing; replay
checks real reachability and preserves those fields. In installed clients, a lost
online POST response keeps the original requires_action journal and never becomes
an offline shift. PWA retains its existing online-only cash-opening path; this
change adds neither a web offline permit nor a web durable financial journal.
An in-flight guard and the owned-scope unresolved-opening check prevent a new
reference during uncertainty. Definitive failed attempts stay intact in recovery
history and are never automatically replayed. Server validation, tenant scoping,
24-hour shift policy and original daily-close barriers are unchanged. The optional
OfflineEmergencyPolicy constructor dependency permits sealed-policy tests without
changing the application's default policy or adding another credential store.

### Electronic sales, connection and refund recovery

Opening and grouped recovery candidate (local, 2026-12-12): installed clients
read `/cash/opening-attempts/:id?openingAmount=...` before treating an uncertain
opening as a blocker. Evidence is scoped to the authenticated company AND opening
user, including administrators. Only an exact original UUID/amount and consistent
OPEN/CLOSED evidence archives the local journal, using compare-and-update rather
than overwriting newer evidence. A closed original permits a new opening; an open
original is recovered without another POST. NOT_FOUND alone never clears an
uncertain action. An explicit opening may retry the SAME original UUID, amount
and signed offline receipt; background reconciliation only reads. A different
verified own current shift may be used while preserving the unresolved identity.
Checks share one flight, rotate bounded candidates, respect server delays and
retain the existing 24-hour/closure/offline authorization rules. No web financial
journal, new permission, schema change or production backfill is introduced.

Recovery review submissions also check exact registered operations (company,
source actor, original operation/session and amount), rechecking inside the
serializable status transition and appending AUTO_REGISTERED_VERIFIED. Existing
resolved cases are idempotent. This changes recovery metadata, never sale,
payment or cash records. The owner's registered sale IDs remain authoritative;
amount-only or approximate history matching is forbidden. Local sale-attempt and
company-review batches confirm existing records sequentially, with cancellation,
owner checks and individual evidence. 429 stops the whole automatic pass and
persists its delay through the existing engine; unavailable/auth-failed lookups
stop instead of sending requests for every remaining action. Archived opening
cases can refresh their already-published review without reviving the incident.

Recovery concurrency follow-up (local, 2026-12-12): lookup observations append
evidence but update the original pending row only if its owner, status, timestamp
and payload still match. SQLite CAS preserves retry/error metadata; the browser
preferences path compares and submits its update without an intervening await.
A stale observation cannot recreate a deleted row or reactivate a resolved one.
Opening flights and their pause/rotation state are keyed by company AND user,
with ownership rechecked after awaiting a shared result. Foreground opening
publication is deferred only for that owner's cash.open actions while their
request is determining its outcome; genuine uncertainty remains publishable.

Only a fresh initial online opening may recover a different already-open shift:
its successful POST must identify the same authenticated user and a valid UUID,
then an uncached opening lookup must confirm the requested original is absent
and return one matching current shift with the same actual amount. The actual
opening balance is cached, never replaced with the amount typed for a new shift.
The unused fresh journal is archived with created=false evidence. Offline replay
and historical recovery retain their original UUID/amount/receipt requirements.
A failed follow-up GET preserves uncertainty rather than being classified as
a definitive rejection of the earlier POST. No API contract or schema is changed
by this follow-up; it requires the compatible opening-evidence GET above.

E31/E32 checkout persists its fiscal intent in `Sale.fiscalVoucherType` and the
E31 sequence expiry in `ncfExpirationDate` before preparation. Preparation checks
that type and uses the frozen expiry; a later client cannot substitute it. No
new sale or fiscal schema is introduced. The E31 expiry is derived from the
authenticated company's authorization in its current numbering environment,
not from an arbitrary checkout date. Range registration/renewal and atomic sale
preparation re-read that authorization under a shared row lock. Capabilities add
the nullable `e31SequenceDueDate` projection for the POS; older clients may still
send the matching date, and newer clients tolerate servers without this field.
Standalone preparation pins the resolved expiry through the allocation check;
a changed authorization is rejected before incrementing the next number.
Fiscal providers invalidate on session/company changes so a late response from
the previous company cannot replace the active company's numbering.
Electronic operations require a real
read-only `/health` preflight with offline cache and retries disabled; interrupted POSTs produce an uncertain result,
never a new offline electronic invoice. Existing Windows durable sale attempts
retain their request identity for reconciliation.

New ordinary sales under the electronic module explicitly persist `NORMAL` in
the existing intent column, with null NCF/expiry. The sale adapter rejects fiscal
preparation for that intent. Printing bypasses the e-CF projection for Normal;
ordinary offline sale queues preserve the marker and existing authorization.
The POS draft stores its selected mode and whether it was chosen explicitly;
a new ticket independently defaults to Normal when the company permits it.
Legacy NULL intents retain their previous behavior without a data rewrite.

`GET /ecf/sales/fiscal?ids=...` projects up to 50 invoice IDs per request, scoped
to the authenticated company and sale owner/admin. It exposes fiscal intent,
reserved/issued e-NCF, environment, status and related E34 documents without
raw provider payloads. Historical reads retain document environments; preparation,
dispatch and print permissions keep their existing environment gates. Ambiguous
multiple originals are shown for review and automatic E34 preparation stops.

Electronic invoices cannot use ordinary sale cancellation. Financial returns
remain transactional; each return prepares its own exact E34 using a stable
refund-derived UUID. A partial return followed by returning the remainder never
relabels the last return as cancellation of the full original amount. Preparation
failure is returned as `ecfCreditPending`, not hidden behind financial success.
`POST /sales/:id/refunds/:refundId/fiscal` checks company, refund ownership relation
and refund permission, then retries only fiscal preparation. It never repeats
cash, inventory or accounting mutations. Automatic preparation beyond the fiscal
tax review window stops explicitly. A prepared note is reused on subsequent
recovery even after another return or passage of time.

Flutter's existing sales history presents these states and actions. Uncertain
fiscal actions require a read-only refresh before another action. Manual E34
preparation persists only its request UUID and payload hash, scoped to company,
user and original document, to prevent a changed request after a lost response.
Electronic sale PDFs require the persisted fiscal print projection. Existing
ticket transports and printer settings remain in use.

### ECF numbering environment boundary

The read-only `GET /ecf/sales/:saleId/print` projection checks sale ownership,
company and configured environment before exposing public fiscal print fields.
`GET /ecf/documents/:id/print` additionally serves standalone E34 representations
under `viewEcfDocuments`, always scoped to the authenticated company and current
environment. Its allowlisted projection includes frozen line amounts and credit
references; it exposes neither the provider response nor credential material.
The document detail uses the existing `UnifiedTicketPrinter.printTicket` and
shared PDF preview/actions. It creates no sale, opens no cash drawer, and emits
or allocates no fiscal number.
DOSA dispatch stores the public `printStamp` column only after a correlated response
and URL/identity/amount/environment validation. It is independent of the reserved
E34 payload and immutable once present; the reader retains legacy
`payloadSummary.printStamp` compatibility. It stores no credential material.
Generic or incomplete observations remain in human review. Authorized DOSA
SANDBOX dispatches record a verified result without enabling production. In
PRODUCTION, both `DOSA_PRODUCTION_EMISSION_ENABLED=true` and
`DOSA_CONFIRMED_DGII_OUTCOMES_ENABLED=true`, together with company opt-in, are
still required. The reviewed contract records a
documented HTTP 200 accepted/conditionally accepted result, requiring the exact
server response receipt, attempt/request/document fingerprints, current company
and environment, consumed sequence, provider identity and validated stored QR.
An atomic transaction freezes the fiscal snapshot and records the receipt/hash
in the status log; an E34 applies its reservation under the existing balance and
original-document guards in that same transaction. The evidence authority is
`DOSA_REPORTED_DGII_RESULT` / `PROVIDER_DECLARED`, not an independently verified
DGII signature. Generic evidence quarantine and authenticity rules are unchanged.
The emission kill switch also blocks result recording. No historical review
state is rewritten merely by deploying this correction. The completed onboarding
view consults backend POS readiness before announcing that emission is available;
certified companies without usable numbering retain the existing range form.
An explicit second save may use a reviewed TEST frontier returned by the server,
without changing the declared authorization or retrying a write automatically.
Flutter shares the projection between
PDF and thermal renderers; printing and reprinting never emit or allocate numbers.
The web preview initializes the matching local PDF.js4.10.38 library/worker
before Flutter startup, with a bounded wait and the existing worker settings.
It needs no rendering CDN. A viewer failure preserves download actions and shows
a clear error instead of an empty sheet.

Numbering ranges, declared authorizations, allocation audit keys and document
external numbers are scoped by company and environment. Documents retain their
environment independently of subsequent company configuration changes. Database
triggers prevent reassignment of an existing document, range or authorization to
another environment. Numbering mutations hold a shared lock on the company ECF
configuration row; a stale client environment is rejected instead of redirected.

DOSA dispatch and pending-document selection resolve the environment from that
company's persisted fiscal configuration. The emission client, encrypted
credential lookup and cache use the same company/RNC/environment scope. The
legacy server environment selector does not redirect company documents; TEST
and authorized PRODUCTION dispatches can coexist. Production still requires
the server permission, company production opt-in and `PRODUCTION_READY`.
An unknown environment or a mismatch during authorization fails before opening
the credential vault. The explicit `POST /ecf/production/enable` transition uses
`manageEcfConfig`, a matching confirmed-company UUID, company configuration row lock, verified certification,
that company's active production credential and both production/confirmed-outcome
server flags. Unresolved TEST results block activation. It audits the transition
without emitting or allocating. Commercial preparation then requires the same
production readiness/gates and environment-scoped numbering. An environment edit
rechecks under lock and cannot silently reverse an activated company to TEST.

DOSA's live persisted dispatch may recover timeout, network or HTTP 5xx failures
with at most three HTTP calls total, preserving the original serialized bytes,
full URL/path (including E34 parameters), credential and e-NCF. Before calls two
and three it rechecks company authorization and credential fingerprint, locks
the company document and appends a hash-only recovery authorization to its status
log. The original `SEND_TO_PROVIDER` claim stays active; no new fiscal allocation
or logical attempt is created. Observed final fiscal results and HTTP 202 stop recovery.
Before initial transport a separate hash-only identity/lease is committed.
`POST /ecf/documents/:id/recover-dosa` permits a later identical POST for an
unknown, stale sending or DGII-pending result, under the existing preparation
permission. It validates every original identity hash and an expired lease while
holding the document lock and configuration shared lock. Each verification is
one HTTP call and a uniquely keyed `QUERY_PROVIDER` attempt; the original
`SEND_TO_PROVIDER` and number remain unique. Completion and unknown-result writes
check latest ownership under lock so a stale worker cannot overwrite recovery.
Historical documents without this proof stay blocked. No schema/dependency is
added by this continuation. See
[current recovery and Normal-sale evidence](ecf/ECF_NORMAL_PRODUCTION_RECOVERY_2026-11-13.md).

Validated RFCE E32 responses can bind a deterministic local receipt reference
without TrackId. The confirmed-outcome recorder may consume a receipt from an
authorized query attempt only with its persisted identity trace. HTTP202 with a
validated complete stamp and provider legend projects `CONTINGENCY`, not fiscal
acceptance. Subsequent acceptance preserves the immutable QR/security/signature;
the old pending legend is no longer displayed once accepted.

Migration `20261113040000_ecf_numbering_environment` conservatively keeps legacy
ranges in production and leaves legacy documents unclassified. It does not copy
TEST ranges or rewind counters. Legacy classification and coordinated API/client
rollout require a reviewed migration plan before any shared deployment; normal
updates cannot classify a NULL document because of the immutability trigger.
See [local validation and deployment limits](ecf/ECF_ENVIRONMENT_NUMBERING_2026-11-13.md).

- `apps/api`: backend API, Prisma schema/migrations/scripts, Dockerfile.
- `apps/fulltech_app`: Flutter app, platform folders, tests, integration tests, PWA Dockerfile.
- `docs`: operational docs, audits, visual evidence, UAT evidence.
- `scripts/uat`: local UAT database and app helper scripts.
- `tools`: local audit/validation helper scripts.
- Root audit/report Markdown files: historical implementation and validation reports.
- `codemagic.yaml`: iOS build/TestFlight workflows.

## Flutter Architecture

The Flutter app is organized around:

- `lib/core`: shared API, auth, routing, theme, widgets, offline/cache/sync, printing, PDF, license, company, app update, network, storage, startup, realtime.
- `lib/features`: feature-oriented screens/data/controllers such as auth, account, catalogo, contabilidad, products, reports, settings, splash, user, ventas, warehouses.
- `lib/modules`: larger business modules such as cash, clientes, compras, cotizaciones, nomina, ventas.

State management uses Riverpod (`flutter_riverpod`). API calls use Dio. Navigation uses GoRouter.

## Routing and Navigation

- Route constants live in `apps/fulltech_app/lib/core/routing/routes.dart`.
- GoRouter setup lives in `apps/fulltech_app/lib/core/routing/app_router.dart`.
- Route access and default-home logic live in `route_access.dart`.
- Auth, bootstrap, company setting, permission, and admin authorization state can redirect users.
- Shared navigation shell/drawer components live in `lib/core/widgets/`.

## Backend Architecture

The API is NestJS. `apps/api/src/app.module.ts` imports modules for auth, users, products, license, telemetry, clients, contabilidad, sales, payroll, cotizaciones, locations, work scheduling, AI assistant, notifications, storage, warranties, cash, reports, purchases, settings, tax, inventory, and warehouses.

`apps/api/src/main.ts` configures:

- UAT safety assertion.
- Request logging.
- Compression.
- Body size limits.
- Global exception filter.
- Static `/uploads` serving.
- Validation pipe with whitelist and non-whitelisted rejection.
- CORS.
- Realtime catalog relay.

## API Communication

Flutter API routes are centralized in `apps/fulltech_app/lib/core/api/api_routes.dart`. Auth/session handling is in `lib/core/auth`, with token storage, interceptors, and session hydration.

## Database and Prisma

Prisma schema is `apps/api/prisma/schema.prisma`. Migrations are under `apps/api/prisma/migrations`; legacy migrations are preserved under `migrations_legacy_pre_phase6`.

The schema includes tenant, user, inventory, warehouse, sale, cash, fiscal, purchase, service-order, payroll, marketing, WhatsApp, CRM, and AI assistant data models.

Important root models/enums include `Company`, `User`, `CompanyMember`, `AuthSession`, `Product`, `Warehouse`, `WarehouseStock`, `Terminal`, `InventoryMovement`, `WarehouseTransfer`, `Sale`, `CashSession`, `NcfSequence`, `Tax`, `PurchaseOrder`, `Client`, `Cotizacion`, `ServiceOrder`, and `AiAssistantConversationTurn`.

Inventory optionality fields are default-preserving and active in sales:
`Company.inventoryEnabled` defaults to enabled, `Product.itemType` defaults to
`PRODUCT`, `Product.trackInventory` defaults to true, and
`SaleItem.inventoryTrackedSnapshot` records whether a sale line physically
affected inventory. Sales, cancellation, and refund restoration use the
persisted sale-item snapshot for historical safety.

## Authentication

Backend authentication uses JWT/passport strategy and auth services/controllers. Flutter stores tokens locally through `TokenStorage` and hydrates sessions on app start. Password recovery and account deletion are present.

DaleVentas client builds are guarded by `ProductConfig`: the production default
API host is `daleventapos-backend.gcdndd.easypanel.host`, and known
wrong-product hosts such as `ventas-fullpos-backend.gcdndd.easypanel.host` are
rejected before API requests proceed. Session bootstrap validates token user and
company identity against the cached user snapshot before rendering an
authenticated tenant.

## Authorization and Permissions

Backend authorization uses `RolesGuard`, role decorators, permission decorators, JWT payload context, `userPermissions`, and optional admin-authorization tokens.

Flutter authorization uses `AppRole`, `AppPermission`, `rolePermissions`, route access checks, and UI-level permission checks.

## Multi-Tenancy

`Company` is the tenant boundary. Backend services commonly call `requireTenant(user)` to obtain `companyId` and scope database queries. Tenant-specific tests exist for products, users, clients, sales, tax, cotizaciones, and related behavior.

Invariant: every tenant-owned read/write must be scoped by authenticated `companyId`, or by a documented global/system ownership rule.

## Licensing

Backend has a `license` module and Prisma license-related enums/models such as `LicenseStatus` and `CompanyLicenseAuditLog`. Products service calls license checks such as product creation limits. Flutter has `core/license` and account license routes.

The local IA/plans candidate adds an opt-in APPYRA Media jobs adapter through
`APPYRA_MEDIA_OCR_PROTOCOL=appyra-jobs`: one multipart POST to `/v1/media`, then
bounded reads of that job's result. It uses the billing company's scoped media
credential, disallows external processing in the request and checks job/capability
correlation and zero external calls before returning OCR text. OCR text is still
untrusted input to existing bank/provisional-payment validation, not proof of
settlement. The synchronous HTTP adapter and CLI worker remain compatible.
The client uploads bytes on web and files on native platforms; only evidence
upload receives an extended timeout. Preparation and production limits are in
`planes-de-pago/22-preparacion-manual-publicacion-20261120.md`; no deployment is
implied by these source changes.

OWNER VALIDATION REQUIRED for commercial plan limits and current production license policy.

Subscription bank receipts retain their authenticated order/evidence endpoints.
`LICENSE_EVIDENCE_STORAGE_DRIVER=r2` opts new writes into a dedicated private
`LICENSE_EVIDENCE_R2_BUCKET`, distinct from the existing media bucket. The S3
transport reuses the current R2 endpoint/credentials; ordinary media callers
retain their default bucket. No public URL or uploads key is created for receipts.
If the media credential is restricted, configure both
LICENSE_EVIDENCE_R2_ACCESS_KEY_ID and LICENSE_EVIDENCE_R2_SECRET_ACCESS_KEY with a
credential limited to the private bucket. The receipt adapter uses the same R2
transport with that credential, leaving global media credentials unchanged.
Partial private credentials fail closed before a request. No credential is
created, rotated or granted access by application startup.
Keys persist `r2:license-evidence/companies/<companyId>/<sha256>.<ext>`; legacy
`<companyId>/<sha256>.<ext>` keys still read from LICENSE_EVIDENCE_DIR, independently
of the current write driver. Reads validate company ownership and file integrity;
CRM admin downloads retain the existing private bridge authorization. Responses
use private/no-store caching. Failed R2 writes never silently switch to disk.
The bucket's disabled public access must be verified externally before rollout;
the application cannot infer Cloudflare bucket privacy from an object key.
No database migration or historical-key rewrite is required. After the first R2
receipt is persisted, keep a backend that understands the new keys; an older
backend cannot read those receipts. Preserve legacy storage and retain the
private bucket setting even if reverting the new-write driver to local.

## Inventory and Warehouse Architecture

Inventory is represented through products, warehouse stock, inventory movements, transfers, terminals, and zero-config state. Relevant modules:

- Backend: `products`, `inventory`, `warehouses`, `terminals`, `purchases`, `sales`.
- Flutter: `features/products`, `features/warehouses`, `core/uom`, `core/offline`.

Multi-warehouse is gated by company settings on the frontend and has backend services/tests.

Sales inventory mutation is gated per line by the effective rule:
`company.inventoryEnabled && product.itemType == PRODUCT &&
product.trackInventory`, limited to supported local catalog products. Flutter
captures this decision in the sale item payload before offline storage, and sync
replay sends the original snapshot so company/product config drift does not
change the physical semantics of an offline sale. Cancellation and refund
restoration never use current product/company config when a sale-item snapshot
exists.

The same effective physical-inventory rule gates purchase receipts with
`updateInventory=true`, product stock adjustments/recounts, and warehouse
transfers. Purchase orders and receipts remain commercial documents for
services and non-inventory products; those lines do not create `WarehouseStock`,
`Product.stock`, or `InventoryMovement` changes. Physical stock reports and
zero-config warehouse stock rows include only tracked `PRODUCT` items, while
Kardex/movement history remains readable for historical audit.

## Offline, Cache, and Sync

Flutter contains `core/offline`, `core/cache`, sync queue services, pending sync actions, offline store, network reachability, and sync status UI. Existing docs include `OFFLINE_SYNC_ARCHITECTURE.md` and `OFFLINE_CAPABILITY_MATRIX.md`.

OWNER VALIDATION REQUIRED for the complete supported offline guarantee per module.

## File, PDF, and Printing Architecture

- API serves local uploads under `/uploads`.
- Storage module supports presigned object uploads and confirmation.
- Flutter contains `core/pdf`, `core/printing`, PDF services in sales/cotizaciones/compras/contabilidad, and printer settings.
- Receipt/ticket rendering and platform printer transports are covered by tests.

## Cash Drawer (Hardware) Integration

Cash-drawer control is a hardware side effect of the POS printing stack, kept
logically separate from documents, sales, inventory, and fiscal records.

Architecture (see `CASH-DRAWER-01` report):

```text
POS cash sale / test button
  -> Printer settings (autoOpenCashDrawer, cashDrawerChannel, printer name)
  -> UnifiedTicketPrinter (sale receipt; success point reached)
  -> CashDrawerService (lib/core/printing/cash_drawer/cash_drawer_service.dart)
  -> CashDrawerCommand.pulseBytesForChannel()  (standard ESC/POS `ESC p`,
     channel Automatic/Pin 2 default; Pin 5 optional)
  -> WindowsRawPrinterTransport (WinSpool RAW) on Windows
     |  MobilePrintService.sendDrawerPulse() on Android/iOS (Bluetooth/LAN)
     -> thermal printer -> RJ11/RJ12 drawer pulse
```

- Centralized: only `CashDrawerService` emits drawer bytes; no screen writes raw
  kick commands. `cash_drawer_command.dart` is the single command source
  (standard `ESC p`, capability-based, no per-brand adapters). The physical
  output channel is modeled explicitly as `CashDrawerChannel`
  (`automatic` / `pin2` / `pin5`) instead of brand branches, because RJ11/RJ12
  pinout differs between printers and drawers. `automatic` resolves to Pin 2,
  which is the historical FullPOS pulse and keeps existing installations
  working unchanged.
- Windows: drawer pulses are sent as a RAW WinSpool job to the configured
  receipt printer regardless of `windowsPrinterMode`, so the normal PDF/driver
  receipt stack is untouched. Because the pulse is a 5-byte device command, the
  drawer transport is created with `checkQueueBeforeWrite: false`: a
  driver-reported queue state (paused/offline/error) is logged as diagnostics
  but never blocks the pulse. Document RAW printing keeps the blocking check.
  Reprints never open the drawer.
- Mobile (Android/iOS): the "Abrir gaveta" toggle embeds the pulse in the
  existing ESC/POS Bluetooth/LAN path; the test action uses
  `MobilePrintService.sendDrawerPulse()` (drawer only, no receipt).
- Web/PWA: no raw drawer commands from the browser; reported as unsupported.
- Failure isolation: a drawer failure never rolls back or corrupts a completed
  sale/print; it returns a non-blocking `PrintTicketResult.warning`.
- Settings: desktop `PrinterSettingsModel.autoOpenCashDrawer` and
  `PrinterSettingsModel.cashDrawerChannel` (local per-device sqflite columns,
  auto-migrated, OFF / `automatic` defaults); mobile `openCashDrawer`.
  Diagnostics: the settings test action accepts a channel override so support
  can try Drawer 2 (Pin 5) without altering saved configuration; the service
  logs printer, channel, pin, byte count, bytes written and Win32 error, and
  returns a `technicalDetail` string (log/report only, never client UI).
- Transport result semantics: `RawPrintStage`
  (`PRINTER_NOT_FOUND` / `OPEN_PRINTER_FAILED` / `START_DOCUMENT_FAILED` /
  `START_PAGE_FAILED` / `RAW_WRITE_FAILED` / `PARTIAL_WRITE` /
  `RAW_WRITE_SUCCEEDED`) distinguishes where the job failed. Partial writes are
  failures. `RAW_WRITE_SUCCEEDED` means **command sent to the spooler**, not
  that the drawer physically opened — FullPOS never claims hardware
  confirmation. The WinSpool path emits a step trace
  (`OpenPrinterW → StartDocPrinterW → StartPagePrinter → WritePrinter →
  EndPagePrinter → EndDocPrinter → ClosePrinter`) to internal logs.
- Command profile is generic `EPSON_ESC_POS` (CR-330K is an Epson-standard
  drawer, SEWOO SLK-TS100 is ESC/POS); no per-brand code branches. The
  real-time `DLE DC4` pulse is intentionally not implemented (no explicit vendor
  evidence); `ESC p` remains the only pulse command.
- Tests: `test/core/printing/cash_drawer/*` cover command bytes, service
  policy/transports, and `printSaleTicket` wiring; widget test covers the
  settings UI section. Physical hardware QA is required before GO.

## External Services

Configured integrations include PostgreSQL, optional Redis, R2-compatible storage, FullPOS product source, Appyra usage telemetry, email/password reset provider variables, EasyPanel, Docker, and Codemagic.

## Deployment Infrastructure

- API Dockerfile builds Node/Nest service and runs `scripts/start-prod.sh`.
- Flutter PWA Dockerfile builds Flutter web and serves with Nginx.
- Codemagic builds iOS artifacts/TestFlight workflows.
- UAT scripts support local Dockerized PostgreSQL and guarded UAT startup.

## Data Ownership Boundaries

- Tenant data belongs to a `Company`.
- Authenticated user context determines active company.
- Some reference/config data may be global or company-specific; code must check schema/service behavior before changing it.
- Storage objects/evidence must be associated back to authenticated service/company records where applicable.

## Observed Risks / Technical Debt

- Documentation is fragmented across many audit and phase reports.
- Root `.env` and app/API `.env` files exist locally with sensitive values; future work must avoid printing them.
- Root `package.json` references an `apps/web` workspace script, but no `apps/web` directory was found.
- `.gitignore` currently lists the observed root/API/UAT/Flutter env files, including `apps/fulltech_app/.env`; any new env-bearing path must be added before it can be considered safe.
- Some API startup paths can run migrations automatically; release work must review environment flags before deployment.
- Root contains temporary/test helper files from previous work that are not part of canonical governance.

### Manual production ECF migration checkpoint —2026-11-13

The reviewed0400/0500/0600 SQL was executed in one bounded transaction after
restoring a verified production backup locally. Prisma5.22 migrate resolve
recorded each original checksum; all223 prior migration rows were retained.
The live API container/image and automatic-migration disablement are unchanged.
Five manifest-bound FULLTECH engineering trials were classified Sandbox with
status/fiscal identity preserved. The candidate separates reviewed terminal
trials from unresolved operational results for production activation and checks
their original numbering frontier on Sandbox declaration/renewal/allocation.
See ecf/ECF_PREDEPLOY_AUDIT_2026-11-13.md for backups, gates and publication state.

### Reproducible API and website build inputs

The root package-lock.json remains the API dependency authority.
scripts/release/sync_api_docker_lock.mjs projects its reachable API graph into
a generated apps/api/package-lock.json for EasyPanel's standalone /apps/api
context. Docker uses npm ci; CI verifies the generated lock with --check.
The script does not resolve new versions. The API Docker builder/runner and
backend CI now pin Node22.23.4 LTS; Nest11 and Prisma5.22 stay on their locked
versions. The static Astro7.4.12 stage pins Node22.23.4-alpine;
no public-page source or API/auth contract was changed by that upgrade.
The final API/PWA stages expose the supplied GIT_SHA as their image revision.

### Electronic sale admission and atomic local preparation

Explicit E31/E32 checkout shares a read-only admission policy with POS
capabilities: fiscal preparation permission, enabled DOSA company, certified
environment, explicit company production activation when applicable, server
gates, own issuer/ACTIVE environment credential metadata and available range.
The sale transaction rechecks admission while holding the company configuration
lock. Financial sale, stock mutations, sequence allocation and local fiscal
draft commit together. A local fiscal validation/mapping failure rolls them all
back. Standalone preparation retains its existing idempotency and committed
numbering semantics.

External dispatch remains after commit. A timeout after sending is an uncertain
fiscal outcome, handled by the existing persisted recovery/idempotency path;
it never justifies deleting the sale or sending a different fiscal identity.

Ordinary ITBIS is not electronic identity. The sale read model adds
hasElectronicFiscalDocument for historical NULL intents linked to E31/E32,
scoped to the active company. New typed E31/E32 are explicit; NORMAL overrides
any fiscal link. Ticket/PDF callers use this identity instead of taxEnabled.
Absent additive fields remain compatible with old ordinary sale responses.

### Guardian administration in APPYRA CRM (2026-11-27)

FullPOS remains the source of Guardian incidents, evidence, diagnoses and alerts.
The CRM exposes an administrator-only backend proxy and a Flutter Guardian module;
platform credentials never enter Flutter. Optional `GUARDIAN_AI_PROVIDER=crm`
uses the CRM's existing AI service and encrypted account through a separate service
credential. Urgent SEV1/SEV2 alerts do not wait for AI. Alert and diagnosis work run
independently. Backend capture and remote telemetry retain a private disk outbox,
with company-scoped identity, original dates and acknowledgement before removal.
Client queues bind new events to company identity and preserve uncertain/rejected
evidence; old unscoped events are not assigned to a new account. New release builds
include Guardian, while server company policy still controls enrollment and ingestion.
Manual opt-out is marked so auto-enrollment cannot silently reactivate it.

Guardian company defaults (2026-11-27): new companies have `guardianEnabled=true`.
Migration `20261127190000_guardian_default_enabled` only enables non-archived
legacy rows with a false flag and NULL decision source; explicit decisions remain
unchanged. Global switches, tenant credentials, license eligibility and quotas
remain authoritative. When auto-enrollment is enabled, an absent company scope
means all eligible companies; explicit empty/allowlisted scopes remain restrictive.
The platform company projection exposes valid credential counts and last use,
not keys. An enabled flag or zero incidents is not proof of a healthy installation.

### Effective plan enforcement and reported installations (2026-12-03 candidate)

LicenseEntitlementsService remains the shared resolver for catalog rights and
unexpired company overrides. The authenticated HTTP commercial interceptor
protects feature mutation entry points; e-CF preparation/admission/first dispatch,
tax settings, pricing, product units and sales also validate at their service
boundaries. A stored module flag cannot replace a paid or granted right.

Production e-CF reservations serialize on a company advisory transaction lock
before the idempotency lookup/document insertion. Existing operations are returned
without consuming another slot. Quota is derived from the company's fiscal rows
and acceptance logs; no new counters or schema changes are introduced. Compound
POS transactions retain their financial, stock, numbering and draft rollback.
Standalone orchestration retains its existing committed-numbering failure policy.

The additive GET /license/entitlements endpoint derives company identity only
from authentication. Flutter scopes its cached rights by company and cancels
requests on disposal. The activity read model adds a bounded, company-scoped
projection of recent installation reports from existing telemetry. Periodic
module-event deduplication is bounded by time and version so a prior event cannot
freeze an installation at its first reported build. CRM and the existing private
bridge transport this additive projection; no device tokens or credentials are
returned. This candidate performs no production migration or rollout.

New AuthService.registerBusiness transactions resolve the existing basico catalog
row and persist its code, version and resource limits with the new trial company.
Missing catalog configuration aborts before creation; existing NULL-plan companies
remain unchanged under the owner's temporary compatibility decision. No dates,
mass backfill or new schema are used to infer legacy eligibility.
