# FullPOS Cloud Testing

Last audited: 2026-09-02.

CODE PASS is not automatically FUNCTIONAL PASS.

## Updater release-signal acceptance (local candidate, 2026-12-10)

- Unit/widget regression: from `apps/fulltech_app`,
  `flutter test --no-pub test/core/app_update test/core/lifecycle test/core/api --concurrency=1`.
- Real PostgreSQL/Socket.IO: from repository root,
  `python scripts/uat/run_updater_signal_windows.py --postgres-only`.
  Requires the owned `fullpos-final-review-pg-20261210` local container with its
  matching ownership label, loopback port 55500 and isolated test database. The
  launcher obtains credentials internally; never paste or log its database URL.
- Native Windows: first `npm run api:build`, then
  `python scripts/uat/run_updater_signal_windows.py` from repository root. The
  launcher refuses to replace an existing process on local port 4004, starts
  an explicit synthetic fixture and isolates Windows storage/process identity.
  It exercises the real relay, native Flutter realtime bridge and manifest GET;
  installers are not executed. The synthetic server requires opt-in and must
  never be deployed. Evidence is saved in a unique ignored `.uat/updater-signal-*`.
- Proxy: `node website/tests/desktop-updater-proxy.mjs` validates actual static
  and runtime-generated NGINX routes in disposable local Docker containers.

These tests do not establish a real affected client's DNS cause, Windows ACLs,
production deployment success or a completed upgrade of a real installation.

## Test Locations

Windows runtime packaging gate (Windows with Inno Setup installed):
`powershell -File scripts/tests/windows_runtime_required.ps1 -MicrosoftRedist <official-signed-x64-exe> -IsccPath <ISCC.exe>`.
Checks missing and tampered runtime rejection and successful embedding of the
valid package in a synthetic UAT installer. The generated fixture is never run
or distributed; installation/startup acceptance still requires a clean test PC.

- Flutter tests: `apps/fulltech_app/test`
- Flutter integration tests: `apps/fulltech_app/integration_test`
- Flutter test driver: `apps/fulltech_app/test_driver`
- Backend tests: colocated in `apps/api/src` as `.spec.ts`, `.tenant.spec.ts`, `.e2e-spec.ts`, and related files.
- Backend manual notes: for example `apps/api/src/sales/manual-tests.md`.
- Visual evidence: `docs/*visual-evidence*` and `docs/final-production-uat`.

No `apps/api/test` directory was found.

## Flutter Commands

Run from `apps/fulltech_app` unless noted:

- Static analysis: `flutter analyze`
- All Flutter tests: `flutter test`
- One Flutter test: `flutter test test/path/to_test.dart`
- Integration test: `flutter test integration_test/path_to_test.dart`
- Web build verification: `flutter build web --release`
- Android build verification: `flutter build apk --release`
- iOS release build without codesign is configured in `codemagic.yaml`.

## Backend Commands

Run from repository root:

- API dev server: `npm run api:dev`
- API build: `npm run api:build`
- API smoke: `npm run api:smoke`
- API migrate dev: `npm run api:migrate:dev`
- API migrate deploy: `npm run api:migrate:deploy`
- API seed: `npm run api:seed`

Run from root with workspace command:

- All backend non-e2e Jest tests: `npm --workspace apps/api test`
- Unit specs: `npm --workspace apps/api run test:unit`
- Integration specs: `npm --workspace apps/api run test:integration`
- E2E specs: `npm --workspace apps/api run test:e2e`
- Security specs: `npm --workspace apps/api run test:security`
- Tenant specs: `npm --workspace apps/api run test:tenant`
- Deletion specs: `npm --workspace apps/api run test:deletion`
- Staging fiscal validation: `npm --workspace apps/api run test:staging:fiscal`
- UAT DB verification: `npm --workspace apps/api run uat:verify-db`

Dangerous or restricted commands:

- `npm run api:seed` / `npm --workspace apps/api run prisma:seed` require explicit authorization.
- `npm run api:migrate:deploy` requires environment verification and explicit authorization outside local/dev.
- Purge, repair, fix, backfill, and `--apply` scripts require explicit authorization.

## CI / Build Validation

`codemagic.yaml` contains:

- iOS release build without codesign.
- iOS TestFlight workflow.
- Flutter pub get.
- Flutter analyze.
- A focused unit/widget test for account settings navigation in TestFlight workflow.
- IPA build and artifact publication.

## Validation Policy

Use this sequence where applicable:

```text
IMPLEMENTATION
-> STATIC ANALYSIS
-> AUTOMATED TESTS
-> FUNCTIONAL VALIDATION
-> VISUAL VALIDATION
-> REGRESSION
-> GO / NO-GO
```

## Definitions

PASS:

- A specific check completed successfully with expected results.

FAIL:

- A specific check did not complete or produced unexpected results.

GO:

- Required static analysis, automated tests, functional validation, visual validation when applicable, and regression checks passed for the task scope.

NO-GO:

- A critical validation failed, required validation could not be executed, environment safety is uncertain, or production/tenant/data risk remains unresolved.

## Functional and Visual QA

User-facing features require functional validation. UI/UX changes require visual validation on relevant form factors when tooling allows it. Use existing visual evidence conventions when extending validated workflows.

## Regression Guidance

- Tenant/auth changes: run affected backend tenant/security tests and Flutter route/access tests.
- Inventory/warehouse changes: run products, inventory, warehouse, UOM, purchase/sale stock tests as applicable.
- Inventory optionality data foundation changes must prove backward
  compatibility for existing companies, products, sales, and old Flutter cache:
  backend schema/API defaults plus Flutter model parsing must keep legacy data
  operating as inventory-enabled, product-tracked behavior unless explicit new
  values are present.
- Sales optional-inventory changes must cover tracked, non-tracked, service,
  company-inventory-off, mixed sale, insufficient-stock, cancellation, refund,
  idempotency, config-drift, offline storage/replay, fiscal/cash, and UoM
  decimal regression paths. Tests must assert that
  `SaleItem.inventoryTrackedSnapshot` is authoritative for cancellation/refund
  restoration.
- Fiscal/sales/tax changes: run sales fiscal, tax, NCF, PDF, and related Flutter tests.
- Cash changes: run cash backend and Flutter cash tests.
- Cash tender/change (EFECTIVO RECIBIDO / DEVUELTA) invariants: run backend
  `cash-change.util.spec.ts` and `cash.net-summary.spec.ts` plus Flutter
  `ticket_cash_change_test.dart` and the ESC/POS + HTML renderer tests to
  verify NET cash accounting, reprint fidelity, exact/over-tender/legacy
  behavior and the legacy `NULL` (no-fabrication) rule.
- UI shell/navigation changes: run routing/navigation/account tests plus visual validation.
- Release changes: run build verification and release checklist.

## Physical Hardware QA (cash drawer / money drawer)

Automated tests are NOT sufficient for a GO on cash-drawer capability. A real
hardware test is required when compatible equipment is available:

1. Connect a standard cash drawer to a compatible thermal receipt printer.
2. Configure that printer in FullPOS (Impresora y tickets).
3. Tap "Probar apertura de caja": the drawer physically opens without printing a
   receipt.
4. Enable "Abrir caja automáticamente" and print an eligible cash sale: the
   receipt prints and the drawer opens exactly once.
5. Disable automatic opening and print again: the receipt prints and the drawer
   stays closed.
6. Verify a non-cash or administrative print (or a reprint) does NOT open the
   drawer unexpectedly.

Without compatible hardware the implementation is CODE COMPLETE but remains
`NO-GO — HARDWARE QA PENDING`; hardware results must never be faked.

## Guardian repair regression (2026-11-27)

Run Guardian unit suites, client `test/core/guardian`, and PostgreSQL Guardian
suites against a disposable loopback database. The added
`guardian.repair.pg.integration-spec.ts` specifically requires local
`guardian_repair_test`. It checks persisted concurrent capture, tenant identity,
old incidents without AI, opt-out and correct monitoring projection.
Do not point the destructive fixture cleanup in older integration suites at a
shared database. Local HTTP receivers and simulated AI must replace paid/external
providers. Verify acceptance versus delivery, restart/retry retention, credentials,
partial acknowledgements, company switches, browser write concurrency and roles.
CRM integration also requires its backend authorization/AI suites, Flutter
navigation/widget checks and visual review at desktop/mobile sizes.
Passing local tests does not certify deployed switches, persistent volumes or
actual WhatsApp delivery; those require controlled rollout and recipient evidence.
