# FullPOS: inventario e integración del trabajo pendiente — 2026-12-04

## Alcance y autorización

El propietario autorizó preparar un único PR de FullPOS, revisando también los
trabajos de otros chats para no perder soluciones. Destino explícito:
`production-main`, aunque el default técnico del repositorio GitHub sea `main`.
No se autorizaron merge, despliegue, cambios productivos ni publicación de release.

Integración propia: `C:/t/fp-updater-recovery-20261204`, rama
`agent/updater-recovery-20261204`, base `75eb80e6`.
No se editaron los archivos de los worktrees fuente. Sus cambios pendientes
continúan allí; no se borraron ramas, commits, archivos ni evidencias.

## Matriz de trabajos

| Trabajo | Procedencia | Estado en este PR |
| --- | --- | --- |
| Recuperación del actualizador, respaldo y diagnóstico DNS | worktree propio, commit `33b49fc8` | Incluido, 16 archivos |
| Protección de planes y extras, registro Básico, cuota mensual E31/E32/E34 | `C:/t/fp-plan-guard-20261203` | Incluido desde snapshot de sus cambios locales |
| Versión reportada por instalación y contrato de actividad para CRM | mismo bloque de planes | Incluido; no presume presencia en línea ni inventario permanente |
| Guardian sin controles visibles en Actualizaciones y ajuste móvil del encabezado | mismo bloque de planes | Incluido; monitoreo y credenciales sin cambios |
| Planes y menú anteriores | commits `47ce2790`, PR #50 y posteriores | Ya incluidos en el historial de producción; no se repiten |
| Móvil/iOS del PR #54 | `3e72913e` y merge `c70701e0` | Ya incluidos; no se repiten |
| Inventario total anterior | `a6e5038e`, `C:/t/fp-total-20261127` | Ancestro de producción; conservado |
| Updater/seguridad de operaciones de otro chat | `d265d0849` → `0a87e92e6` | Patch ID idéntico; ya incluido en producción |
| Créditos y abonos | `96b561c7c` → `9e0ded51f` | Patch ID idéntico; ya incluido en producción |
| Guardian durable y alertas | `179a82b32` → `11651af4c` | Patch ID idéntico; ya incluido en producción |
| Acceso local seguro | `db93ce186` → integración `21a539a28` | Código ya presente; `offline_login.dart` coincide exactamente. Los patches completos no son idénticos: se conservan las adaptaciones de integración |
| Correcciones e-CF/ITBIS, turnos de 24 h, apertura y Productos | PR #64/#65/#66, base actual | Ya incluidos; no se reemplazan con copias anteriores |
| SEO del sitio público | `444871c8`, `f48f4cbe`, `27073a9f`, merge `75eb80e6` | Ya incluido en la base; rutas existentes conservadas |
| Ajustes complementarios de CRM de planes/dispositivos | `C:/t/crm-plan-guard-20261203` | Otro repositorio; preservados, no publicados en este PR de FullPOS |
| Variantes históricas, instaladores viejos, previews, backups y evidencias | inventario ampliado descrito abajo | Conservados; no incorporados automáticamente al código actual |

El bloque fuente de planes tiene 48 archivos. Se aplicó una copia de su diff
mediante integración de tres vías, sin conflictos. Los dos documentos canónicos
comparten cambios con el updater; ambas aportaciones permanecen. No hay cambios
de esquema Prisma, nuevas migraciones ni actualización de dependencias.

## Inventario ampliado y límites

Se revisaron 127 worktrees registrados entre las dos copias locales del repositorio;
63 tenían entradas pendientes. Se inventariaron 170 ramas locales del checkout
histórico: 138 son ancestros demostrados de `production-main`; 32 cabezas locales
no estaban en la base de objetos actual. Esa última clasificación NO significa
que su funcionalidad falte: puede existir bajo otro SHA por integración, como
ocurre con crédito y updater, comprobados con patch ID.

La comparación de contenido reunió 2.159 entradas (no son 2.159 funcionalidades):

| Clasificación automática | Entradas |
| --- | ---: |
| Contenido exactamente presente en producción | 933 |
| Delta de tres vías ya conservado en producción | 173 |
| Variantes históricas con conflicto | 233 |
| Deltas aplicables que requieren revisión | 92 |
| Rutas no presentes en la base | 38 |
| Archivos no seguidos con variantes de contenido | 94 |
| Imágenes, binarios o evidencias grandes | 459 |
| Entorno, generados o backups | 135 |
| Sin diferencia de contenido | 1 |
| Export temporal incompleto, preservado | 1 |

Las categorías son indicios de revisión, no una instrucción de importación. Incluyen
los bloques recientes de este PR y variantes antiguas de interfaces, fiscal,
autenticación e instaladores. Por ejemplo, un delta antiguo de la caché añade
`storageKeyFor`, que ya existe en la implementación actual; el manejador actual
también reconoce `PRODUCT_LIFECYCLE_*`. Un patch aplicable no demuestra una
funcionalidad ausente. No se reactiva una implementación anterior solo para
vaciar `git status`.

Quedan preservados y localizados, sin atribuirles validación actual: previews de
diseño, pruebas antiguas de autorización comercial/IA, variantes de límites del
proveedor de Guardian y ensayos de instaladores/VC++. Requieren revisión específica
si se desea retomarlos; este PR no afirma haber integrado todas esas variantes.
Tampoco sustituye la validación Android/iPhone pendiente que documenta el trabajo
histórico de acceso local.

El checkout histórico no pudo hacer fetch por una referencia inválida bajo
`refs/codex/turn-diffs/checkpoints`. No se borró ni reparó esa referencia. La copia
aislada sí completó la descarga del historial y permitió las comprobaciones de
ancestría e integración. Este problema de metadatos local no se oculta como si
fuera una pérdida de código o un fallo del servidor.

Inventarios locales completos, con rutas y hashes, sin contenido de credenciales:

- `.uat/fullpos-worktrees-inventory.json`
- `.uat/fullpos-content-comparison.json`
- `.uat/fullpos-branch-inventory.json`
- `.uat/plans-integration.patch`

No se publican backups ni archivos de entorno. El listado completo de los 48
archivos de planes está también en `PLAN_ENTITLEMENTS_DEVICES_20261203.md`; el
listado de updater, en `UPDATER_RECOVERY_20261204.md`.

## Validación sobre la versión combinada

| Comando / verificación | Resultado |
| --- | --- |
| `npm ci` | Instalación completada; lockfile conservado |
| `npm run api:build` | PASS: Prisma generate y TypeScript |
| `npm --workspace apps/api test -- --runInBand --watch=false` | 282 suites / 3.241 pruebas PASS; 61 suites / 628 pruebas omitidas |
| PostgreSQL local: planes, administración CRM, preservación fiscal y actividad | 4 suites / 43 pruebas PASS |
| `flutter analyze` | PASS, sin incidencias |
| `flutter test --no-pub --concurrency=4` | 3.135 PASS; 10 omitidas |
| `flutter build web --release` | PASS, 92,4 s; JS, sin afirmar compatibilidad WASM |
| Integración nativa Windows del updater con configuración UAT/loopback explícita | PASS, 1 prueba; compilación 46,5 s |

Snapshot del bloque de planes: SHA256
`9e96de03519a6157418dc8f565c76e64bf2f8f2c60ac8e47b4f75f4f3c194ebc`.
El worktree fuente conserva sus 48 entradas pendientes después de integrarlo.
Las capturas y registrantes regenerados al ejecutar las pruebas se restauraron
a la base, sin revertir archivos de implementación.

La base utilizada por las cuatro suites es exclusivamente el contenedor local
`fullpos-plan-guard-local-20261203`, puerto loopback 56711, base de fixtures.
El primer intento omitió el usuario predeterminado de ese contenedor y falló
antes de conectar. Se corrigió únicamente la configuración del proceso de prueba;
la repetición completa aprobó las 43 pruebas. No se modificó autenticación para
hacerlas pasar. No se ejecutaron migraciones ni seeds.

Las suites PostgreSQL verifican datos reales locales con resultados fiscales
simulados; no enviaron facturas al proveedor ni usaron empresas productivas.
Los tests generales omitidos no cuentan como aprobados. La validación nativa
del updater y la aceptación NGINX de su informe no prueban la instalación final
del release en el cliente afectado.

`npm ci` reporta 17 avisos existentes (1 bajo, 10 moderados, 5 altos, 1 crítico).
Este PR no cambia paquetes ni lockfile; esos avisos requieren evaluación separada
antes de elevar el dictamen a publicación productiva general.

## Publicación segura

Se preparará el PR como borrador para revisión y controles. El propietario conserva
merge y deploy. Sigue pendiente comprobar el respaldo HTTPS tras publicar la PWA,
generar el instalador Windows oficial desde el merge y validar una actualización
controlada desde una versión real anterior. No distribuir los artefactos locales
de validación, que usan destinos loopback/UAT.

GO para revisión del PR; NO-GO para merge/despliegue automático y distribución.

## Corrección del control HTTP de GitHub — PR #68

El control `api-security` del run `47446004025` aprobó las pruebas generales y
los contratos CRM/atómicos, pero sus tres suites fiscales HTTP fallaron: 44/44.
La validación local inicial no había ejecutado ese paso E2E completo. Se reprodujo
el mismo resultado localmente, sin alterar la implementación para hacerlo pasar.

Causa: las bases desechables de esas suites aplican migraciones, pero no creaban
el catálogo Básico ahora requerido por el registro. El POST de registro respondía
503 antes de llegar a los escenarios fiscales. Además, sus empresas ficticias
necesitan derechos comerciales fiscales explícitos, pues el nuevo Básico no los
incluye. La solución no permite que Básico emita e-CF.

Se añadió `apps/api/src/testing/fiscal-http-plans.ts` y se adaptó únicamente la
preparación de estas tres suites. El helper crea un Básico restringido y un plan
fiscal ficticio, y se niega a escribir fuera de bases loopback con los prefijos
efímeros de esas suites. No se invoca el seed productivo. Se agregó una prueba
HTTP que registra Básico, comprueba 403 sin cambios fiscales y solo permite
activar después de una asignación explícita de plan fiscal dentro del fixture.

Evidencias adicionales:

- Mismo comando E2E de CI, las tres rutas originales y `--forceExit`: 3 suites,
  45 pruebas PASS (44 originales más la regresión comercial).
- Cuatro suites focalizadas de fixtures, registro, derechos e interceptor:
  23 pruebas PASS. Incluyen rechazo de destinos no desechables antes de escribir.
- `npm run api:build`: PASS después de la corrección; Prisma generate y TypeScript.
- `git diff --check`: PASS. No se modificaron pruebas para omitir escenarios,
  ni la lógica productiva de registro o derechos para aceptar las fixtures.
- Logs: `C:/t/pr68-e2e-before.log`, `C:/t/pr68-e2e-after.log` y
  `C:/t/pr68-fixtures-unit.log`.

Las suites crean, migran y eliminan sus bases nuevas locales como ya hacían
antes. No se ejecutaron migraciones productivas, ni se emitió ante DGII/DOSA,
ni se cambiaron guardas, reglas comerciales, esquema, credenciales o flags del
servidor. Los demás trabajos del PR permanecen conservados.
