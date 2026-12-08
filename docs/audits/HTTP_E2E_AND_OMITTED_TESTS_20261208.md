# E2E por HTTP real + pruebas omitidas — 2026-12-08

## Qué se ejecutó de verdad

API real (`node dist/main.js`), PostgreSQL real aislado y HTTP real (sin adaptador falso), sobre la base `daleventa_uat_local` creada con `initdb` en el puerto 55500.

| Prueba | Resultado |
| --- | --- |
| `POST /auth/login` con el UAT sembrado | Token emitido |
| Venta + reintento con el mismo `clientRequestId` | **Mismo `id`** (idempotente) |
| Mismo `clientRequestId` con otra cantidad | **409 `IDEMPOTENCY_PAYLOAD_MISMATCH`** |
| Stock real a 0 + venta | **409 `INSUFFICIENT_WAREHOUSE_STOCK`** |
| PostgreSQL tras el rechazo | ventas 0, partidas 0, movimientos de inventario 0, documentos e-CF 0, stock 0 |
| Venta válida | 1 movimiento de inventario con `quantity_delta = -1` |

Scripts reproducibles: `apps/api/scripts/audit/http-e2e/`.
Seed exigido por el propio repo: `APP_ENV=uat`, `UAT_LOCAL_ONLY=true` y base `daleventa_uat_local` (guardas del seed; no se relajaron).

## Pruebas omitidas: estado real

| Prueba | Antes | Ahora |
| --- | --- | --- |
| `offline_mayoreo_http_acceptance_test` | omitida (exige API desechable en `127.0.0.1:46554`) | **EJECUTADA y APROBADA** (1/1) con la API real en ese puerto |
| `offline_store_uat_copy_test` | omitida | **BLOQUEADA**: exige la copia histórica `C:\src\fullpos-offline-safe-48h\.uat\phase15-sqlite-copy` con 8 ventas y la acción `quotes.create:local_quote_1791944878261619`. No existe en este equipo y fabricarla invalidaría la prueba |
| `phase16_process_worker_test` | omitida | **BLOQUEADA**: exige el banco `C:\src\fullpos-offline-safe-48h\.uat\phase16-process-bench\*` con `FULLPOS_PHASE16_NONCE` y relanzarse como hijo |
| Seguridad (4 omitidas) | suite `guardian.security.pg.integration-spec` gated por `READER_URL` | Con `READER_URL` apuntando a la base aislada: **16 aprobadas**; quedan 2 suites (18 pruebas) omitidas por sus propias variables en `test:security` |

## Lo que sigue sin cubrirse

La prueba conjunta Flutter→HTTP (el repositorio Flutter hablando con esta API) no se ejecutó: el cliente necesita la identidad de sincronización (terminal/almacén/dispositivo) que la app resuelve en su arranque, y montarla en un test exige reproducir ese cableado. El cliente está probado con SQLite real y la API con HTTP real; falta el eslabón entre ambos.
