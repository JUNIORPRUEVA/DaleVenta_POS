# Windows updater: controlled recovery and isolated fallback

## Authorization and scope

Owner authorized local implementation after the read-only DNS investigation.
Worktree: C:/t/fp-updater-recovery-20261204.
Branch: agent/updater-recovery-20261204.
Base: origin/production-main 75eb80e6 (includes the existing SEO integration).
Other worktrees and pending plan/CRM changes remain untouched.
No push, merge, release, installer execution, production configuration, DNS,
database changes, financial operations or service restarts are authorized here.

## Evidence and acceptance plan

Audit: 10 stored DNS 11001 incidents across LANOTABAR, SIJO and FULLTECH; eight
include lifecycle resume. This association does not establish the DNS origin.
Build 153 source and installed AOT matched the official release. Public check
routes returned matching metadata for 150/153. Full 43,034,189-byte installer
download matched d82e44fbc6856e2a3a8118a9191f3ae48db4b2d8b4e753237871f081c1b81bb4.
The package was not executed. No simultaneous client network capture exists.
Siarah's build-150 filesystem permission error remains a separate case.

Confirmed code defect: lifecycle consumed its 30-minute update throttle before
the check outcome; the updater had neither bounded request retries nor automatic
recovery. Correcting these does not prove the initial DNS cause is resolved.

Acceptance: failed/skipped checks do not consume successful lifecycle throttle;
single-flight; bounded GET-only retries; no TLS/authentication/redirect bypass;
background work paused; delayed recovery and acceleration on server reachability;
disposal cancels scheduled work; preserve prepared packages and existing trust,
hash, signature, installer handoff and financial safety rules.

## Implementation boundaries

- Repository makes at most three public manifest GETs per logical check, with
  500/1000 ms waits. Only transient socket/timeouts and selected HTTP 5xx/408
  qualify. Invalid manifests, cancellation, certificate errors, 401/403/404/429
  do not trigger host bypass. Redirects are not followed.
- Only the exact official production backend receives the fixed HTTPS backup
  https://fullposcloud.fulltechrd.com/desktop-updates/check. Injected clients,
  other hosts, web and local/UAT endpoints do not acquire a production fallback.
- A missing backup route (404 after a primary transient error) preserves the
  original recoverable primary error. This supports PWA rollback compatibility.
- Both static NGINX and generated runtime NGINX add this exact public GET route.
  It targets only /api/app-updates/check on daleventapos_backend:4000 through
  Docker DNS. No external EasyPanel hostname is used for that hop. Authorization,
  cookies and request bodies are not forwarded; responses have no-store. This
  route is not a general-purpose backend proxy. Existing /api, webhook, uploads
  and SEO rules are unchanged. Existing proxy TLS settings are not weakened.
- Controller automatic recovery is enabled by normal startup, with 15-second,
  1-minute, 5-minute and capped 15-minute waits while foregrounded. Server
  reachability can accelerate pending recovery; repeated wake signals are bounded.
  Success cancels recovery. Certificate/local failures remain separately visible.
  Existing financial/authentication retry policies are not changed.
- Lifecycle throttle is recorded only for a completed successful check. Failed
  and skipped callbacks remain eligible; simultaneous lifecycle tasks are shared.
- Logs distinguish native DNS 11001, socket, timeout, TLS, HTTP and format errors
  and record successful check recovery locally. Existing Guardian historical
  incidents are not automatically resolved or rewritten.

## Validation record

Validation scope includes unit/widget tests,
actual loopback HTTP, native Windows Flutter acceptance, private Docker NGINX
acceptance (static and runtime), analysis, relevant website regression and builds.
All fixtures are synthetic and local. Native acceptance does not install the
package or simulate a paid/fiscal transaction as externally verified.

Completed checks:

- `node website/tests/desktop-updater-proxy.mjs`: PASS for real NGINX 1.31.6 in
  disposable Docker, both static configuration and runtime-generated template.
  Docker service resolution, fixed path/query, no-store, credential stripping,
  POST denial and lack of arbitrary path forwarding were asserted. GET implies
  HEAD permission under NGINX limit_except; application retries only issue GET.
  Existing runtime /api route remained functional. Fixture NGINX disables only
  optional Brotli directives because the stock image lacks the project's module.
  This does not claim a TLS-edge or full production-image test.
- `node --test website/tests/*.test.mjs`: 25 PASS, no skips.
- Scoped Flutter updater/lifecycle/API regression: 139 PASS, two opt-in skips
  before the final added tests. Final repeat: 143 PASS, two opt-in skips.
- Full Flutter regression: 3,128 PASS, 10 skipped, zero failures (6m57s).
  The last parser compatibility simplification and numeric-string regression
  were subsequently covered by the final scoped repeat; the complete suite was
  not repeated after that minimal change. Existing parser remains authoritative.
  Skips are environment-specific/opt-in UAT, isolated TLS/API, W13 visual and
  browser-only cases; they are not counted as executed acceptance.
- Final `flutter analyze`: PASS, no issues (7.8s).
- `flutter build web --release`: PASS (92.5s compilation). Local loopback
  environment only; this artifact is not prepared for production distribution.
- Native `flutter test -d windows integration_test/updater_recovery_windows_test.dart`
  with explicit loopback/UAT flags: PASS, one test on the actual Windows Flutter
  engine. Real connection refusal and HTTP 503, then 200 from a loopback backup;
  automatic reachability recovery, no installer launch and no financial/session
  activity. Installed-version and persistence/installer boundaries use fixtures;
  real installation/upgrade and a real client DNS outage are not claimed.
- Native compilation succeeded. The first launch exposed a pre-existing CMake
  executable-name selection mismatch (Flutter chose the UAT name while CMake
  produced the normal name). Explicit FULLPOS_WINDOWS_CHANNEL=uat-mayoreo plus
  isolated root/UAT flags was used; no production build files were changed to
  hide that mismatch. A UAT marker isolates the native process mutex.
- The native fixture initially asserted inside an HTTP callback during a guarded
  tester.pump. Assertions now evaluate collected request data in the test body.
  That teardown also exposed an in-flight completion after controller disposal;
  mounted guards and a dedicated unit regression now cover that actual race.

Evidence (outside Git): C:/t/updater-proxy-acceptance.log,
C:/t/updater-website-regression.log, C:/t/updater-recovery-scoped-tests.log,
C:/t/updater-recovery-windows-integration.log, C:/t/updater-recovery-final-analyze.log,
C:/t/updater-recovery-full-flutter.log, C:/t/updater-recovery-final-scoped.log,
C:/t/updater-recovery-web-build.log.

No backend source, schema, licenses, tenant data, financial retry configuration,
installer signatures, update trust policy or global DNS settings are changed.
The earlier general /api proxy upstream-TLS configuration is outside this patch;
the new route avoids that public-domain hop instead of claiming it was hardened.

## Rollout and remaining gates

1. Review the final diff and publish the PR only after separate authorization.
2. Merge after CI approval. Preserve the old backend hostname and existing data.
3. Build and deploy the combined PWA with the new route before distributing the
   new Windows release. No new production variables or migration are required.
4. Verify that exact HTTPS route through the real TLS edge and its metadata/hash.
5. Build a clean official Windows installer from the merged commit, with the
   intended production API and unchanged signature/unsigned policy. Local test
   artifacts use a loopback UAT target and must not be distributed.
6. Controlled upgrade and rollback from real 150/153 installations remain release
   gates. An existing installed executable does not gain new code without updating.

Rollback: keep the old Windows/backend targets. PWA rollback may remove the new
fallback route; clients retain primary transient recovery. No database restoration
is part of rollback. The fallback shares the same server: it is not backend HA,
does not provide Internet offline and cannot guarantee elimination of all DNS errors.

No production GO is implied by local automated tests. Affected-device evidence
is still needed to identify the original DNS failure mechanism.

## Final change inventory and verdict

All paths below are relative to this isolated worktree:

- apps/fulltech_app/lib/core/app_update/app_update_controller.dart
- apps/fulltech_app/lib/core/app_update/app_update_repository.dart
- apps/fulltech_app/lib/core/app_update/update_check_failure.dart
- apps/fulltech_app/lib/core/app_update/update_check_native_error_io.dart
- apps/fulltech_app/lib/core/app_update/update_check_native_error_stub.dart
- apps/fulltech_app/lib/core/lifecycle/app_lifecycle_coordinator.dart
- apps/fulltech_app/lib/main.dart
- apps/fulltech_app/nginx.conf
- apps/fulltech_app/docker-entrypoint.sh
- apps/fulltech_app/test/core/app_update/update_check_resilience_test.dart
- apps/fulltech_app/test/core/lifecycle/app_lifecycle_coordinator_test.dart
- apps/fulltech_app/integration_test/updater_recovery_windows_test.dart
- website/tests/desktop-updater-proxy.mjs
- docs/ARCHITECTURE.md
- docs/PRODUCT_SPEC.md
- docs/audits/UPDATER_RECOVERY_20261204.md

Final diff reviewed; git diff --check PASS. Test-generated screenshots and
plugin registrants were restored to the clean starting tree, without reverting
implementation files. No dependencies were upgraded. Existing W13/browser/UAT
opt-in tests are not represented as functional checks of this patch.

GO for local implementation review and PR preparation. NO-GO for production or
installer distribution until the explicit rollout gates above are completed.
No commits, push, merge, production actions or release publication performed.
Known separate filesystem-permission incident remains outside this DNS patch.

## Owner-requested second verification — 2026-12-04

Re-read startup wiring, lifecycle success/throttle handling, controller recovery,
foreground/dispose guards, error classification and endpoint selection. No new
code defect was established and no implementation changes were needed.

- `flutter analyze`: PASS, no issues (87.5s).
- `flutter test --no-pub test/core/app_update test/core/lifecycle test/core/api
  --concurrency=1`: PASS, 143 tests, two existing opt-in skips.
- Native Windows integration repeated with the same explicit isolated UAT roots,
  channel and loopback flags: PASS, one test. Synthetic initial connection failure
  is intentional; its diagnostic stack trace is expected evidence, not a test
  failure. It recovered automatically without installer launch.
- NGINX Docker static/runtime acceptance repeated: PASS. First invocation failed
  because local Docker Desktop was stopped (missing Linux engine pipe); after
  starting the local engine, the identical test passed. No server was restarted.
- `node --test website/tests/*.test.mjs`: PASS, 25 tests, no skips.
- Read-only public metadata query for build 150 still offers build 153. Its
  installer download host is R2, separate from the EasyPanel API hostname; no
  signed URL or credentials were printed, and no installer was executed.
- `git diff --check`: PASS. No backend/fiscal/auth/license source changes.

Evidence: C:/t/updater-recheck-analyze.log, C:/t/updater-recheck-scoped.log,
C:/t/updater-recheck-native.log, C:/t/updater-recheck-proxy.log,
C:/t/updater-recheck-web-tests.log. Previously recorded full-suite and web-build
results remain evidence from the earlier run, not newly repeated checks.

Verdict unchanged: verified local recovery fix, not a claim of a deployed fix or
universal DNS resolution. Real affected-device upgrade and HTTPS-edge verification
remain pending release gates. No push, merge or deployment performed.
