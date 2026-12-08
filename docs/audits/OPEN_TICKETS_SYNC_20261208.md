# Sincronización de tickets abiertos entre dispositivos

Fecha: 2026-12-08 · Worktree `C:\t\fp-quote-pdf-20261206` · Base `3e3467478`.

## Síntoma

Windows, la PWA y el móvil mostraban cantidades distintas de tickets abiertos.
El servidor conservaba 12 tickets de FULLTECH y cada equipo veía una lista
diferente.

## Causas confirmadas en código

1. **Lectura rota.** `SalesController` declara `@Get(":id")` con
   `ParseUUIDPipe` y estaba registrado **antes** que
   `OpenSalesTicketsController`. Express resolvía `/sales/open-tickets` como la
   venta con id `open-tickets` y respondía 400, así que la app nunca recibía la
   lista del servidor.
2. **Sin refresco.** El temporizador de 2 minutos solo llamaba a
   `_loadProducts`; no volvía a pedir los tickets. Al volver a la app o entrar a
   Facturación tampoco se refrescaban.
3. **Sobrescritura completa.** La app enviaba la lista local entera con `PUT` y
   el servidor reemplazaba el JSON. Un equipo que solo conocía dos tickets
   borraba los doce del servidor.

## Corrección

### API (`apps/api`)

- `sales.module.ts`: `OpenSalesTicketsController` se registra antes de
  `SalesController`; la ruta literal gana al comodín `:id`.
- `PATCH /sales/open-tickets`: fusión por ticket. Conserva lo que otros equipos
  tengan guardado y devuelve el estado fusionado.
- `open-sales-tickets.merge.ts`: reglas puras y probadas:
  - gana la versión con `updatedAt` más reciente;
  - una lápida (`deletedAt`) solo gana si no es anterior a la edición;
  - las lápidas se conservan 30 días y luego se podan;
  - sin marcas de tiempo gana la copia con más contenido real;
  - los tickets vacíos de cada dispositivo no se sincronizan;
  - un ticket con cliente seleccionado sí cuenta como trabajo real.
- `mergeState` bloquea la fila con `SELECT ... FOR UPDATE` dentro de una
  transacción y reintenta una vez si dos equipos crean la fila a la vez.
- `PUT` se conserva para versiones antiguas de la app.

### App (`apps/fulltech_app`)

- `_DesktopTicketDraft.updatedAt`: cada cambio real marca la versión del ticket.
- `_ticketTombstones`: al eliminar un ticket se guarda una lápida para que el
  borrado llegue a los demás equipos y no se resucite.
- `_persistEditorDraftSnapshot` usa `PATCH` (fusión) y adopta el estado
  fusionado del servidor.
- `selectBillingDraftSnapshotForRestore` ya no elige una lista completa:
  fusiona por ticket y nunca descarta los que solo conoce el otro lado.
- Refresco de tickets al entrar a Facturación, al volver a la app y en cada
  ciclo de 2 minutos. Si el ticket activo no cambió, el editor no se toca.
- Los tickets vírgenes locales no se envían; inicialmente no aparecen repetidos
  en la lista compartida.

## Aislamiento multiempresa (verificado)

- La empresa sale del **token**: `requireTenant` usa la membresía activa que
  resuelve `jwt.strategy` en el servidor, nunca un `companyId` del cuerpo ni de
  una cabecera.
- `getState`, `mergeState` y `replaceState` leen y escriben solo la fila
  `open_sales_ticket_states` de esa empresa.
- `sanitizeTicket` **reescribe** el `companyId` de cada ticket entrante con la
  empresa autenticada: no se puede inyectar otra empresa.
- La fusión descarta filas guardadas que declaren otra empresa (defensa ante
  datos corruptos heredados).
- En la app, la caché local está separada por empresa
  (`cotizaciones:editorDraft:company:<id>`); al cambiar de empresa se persiste
  la anterior y se limpian sus lápidas.
- Las respuestas de tickets se validan contra la empresa activa antes de
  aplicarse (lectura, refresco y fusión); una respuesta ajena se ignora.
- El filtro de fusión descarta filas con `companyId` distinto y conserva las
  que no lo declaran (lápidas y formatos antiguos del propio equipo).

## Evidencias ejecutadas (2026-12-08)

| Comprobación | Resultado |
| --- | --- |
| `npx jest --runInBand --testPathPatterns="src/sales/.*\.spec\.ts$"` | 18 suites / 187 pruebas PASS |
| `open-sales-tickets.merge.spec.ts` | 14 pruebas PASS |
| `open-sales-tickets.service.spec.ts` | 6 pruebas PASS (incluye 2 de aislamiento) |
| `sales.module.route-order.spec.ts` | 1 prueba PASS |
| `npx tsc -p tsconfig.build.json --noEmit` | EXIT 0 |
| `flutter analyze` | Sin incidencias |
| `flutter test test/modules/cotizaciones test/modules/ventas test/features/offline` | 495 pruebas PASS |
| `billing_ticket_merge_test.dart` | 12 pruebas PASS (incluye 2 multiempresa) |
| `billing_ticket_restore_snapshot_test.dart` | 5 pruebas PASS |
| `flutter build web --release` | PASS |

## Límites

- No se modificó ningún ticket, venta ni dato del servidor.
- No se probó con tres dispositivos reales ni contra la base de producción; la
  validación es de código y pruebas. Las reglas de fusión están cubiertas por
  pruebas unitarias en ambos lados.
- Los clientes con la versión anterior siguen usando `PUT` hasta actualizarse;
  durante la ventana de versiones mixtas pueden seguir sobrescribiendo. Se
  recomienda actualizar los tres dispositivos.
- Orden de despliegue: primero la API (PATCH y orden de rutas), luego la app.

## Veredicto

**GO local** de la corrección. Pendiente de despliegue coordinado y de una
verificación manual en móvil + PWA + Windows después de actualizar los tres.
