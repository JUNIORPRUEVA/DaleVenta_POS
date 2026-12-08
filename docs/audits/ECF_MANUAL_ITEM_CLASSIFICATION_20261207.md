# e-CF: clasificación fiscal de partidas manuales y conservación del comprobante

Fecha: 2026-12-07 · Rama `agent/quote-pdf-discount-20261206` (worktree
`C:\t\fp-quote-pdf-20261206`) · Base `3e3467478`.

## Alcance

Corregir el incidente del cobro con comprobante electrónico cuando la venta
lleva partidas manuales (fuera de catálogo):

1. El vendedor clasifica cada partida manual como **Producto** o **Servicio**.
   El formulario arranca en **Producto** con un interruptor compacto para
   cambiarla a Servicio; el cobro de partidas antiguas sin clasificar exige una
   elección explícita.
2. Si elige E31/E32 y quedan partidas sin clasificar, al cobrar se piden
   únicamente esas partidas.
3. La clasificación viaja con el ticket y sobrevive a cerrar, recuperar y
   reabrir la aplicación.
4. Un rechazo por clasificación es definitivo: se informa y **no** crea un
   cobro pendiente de recuperación.
5. Recuperar un ticket E31 mantiene E31; nunca se degrada en silencio a Normal.
6. La clasificación fiscal no controla inventario.
7. El backend valida la regla antes de crear la venta.

No se modificó ni se volvió a cobrar la venta normal de RD$23,300 existente.

## Causa observada

- El intento de cobro se reservaba **antes** de enviar la venta, de modo que
  cada reintento creaba un pendiente nuevo; el servidor, además, no comprobaba
  la clasificación de las partidas manuales antes de la transacción.
- La recuperación reconstruía los artículos desde el payload, pero el payload
  original no transportaba la clasificación ni el comprobante elegido.

## Cambios

### API (`apps/api`)

- `sales/dto/create-sale.dto.ts`: `manualItemType?: "PRODUCT" | "SERVICE"` con
  `@IsOptional() @IsIn(...)`; los clientes anteriores (sin campo) siguen
  aceptándose.
- `sales/sales.service.ts`: una partida manual toma `itemTypeSnapshot` de la
  declaración del vendedor; al vender desde una cotización se empareja la
  partida con su declaración **por contenido** (nombre, cantidad y precio), no
  por posición. Con E31/E32, si alguna partida queda sin clasificar se rechaza
  con `ECF_LINE_CLASSIFICATION_UNCONFIRMED` **antes** de abrir la transacción:
  no se crea venta, ítem ni intento en el servidor.
- `sales/manual-item-classification.util.ts`: emparejamiento determinista y
  sin reutilizar declaraciones. `orderBy createdAt` empata entre filas de la
  misma transacción, así que depender del índice podía asignar la clasificación
  de una línea a otra.
- Prueba `sales/dto/create-sale-manual-item.spec.ts`: acepta `PRODUCT`,
  `SERVICE` y ausencia del campo; rechaza valores desconocidos. Requiere
  `import 'reflect-metadata'` para poder importar el DTO decorado.
- Prueba `sales/manual-item-classification.util.spec.ts`: orden distinto,
  duplicados idénticos, contenido que no coincide, productos de catálogo,
  formato decimal y valores desconocidos.

### App (`apps/fulltech_app`)

- `_ManualFiscalTypeSwitch` (pantalla de facturación): recuadro compacto y
  cuadrado con **Producto** por defecto y un interruptor pequeño para cambiar
  a **Servicio**.
- `DesktopManualItemPanel` y el diálogo móvil de partida manual: arrancan en
  Producto; al editar un ticket se conserva la clasificación guardada.
- El aviso de cobro para partidas antiguas sin clasificar sigue **sin
  preselección**, con Confirmar deshabilitado hasta elegir: esa declaración no
  se adivina.
- `_confirmEcfModeForSale`: con E31/E32 pide solo las partidas manuales sin
  clasificar, numeradas (`1 de N`), con **Confirmar deshabilitado** hasta
  elegir. El precio y el total de la venta no se alteran.
- `CotizacionItem.manualItemType` + `toMap`/`fromMap`: la clasificación se
  guarda y restaura con el ticket, también al reabrir la app.
- `SaleDraftItem.manualItemType` + `toPayload`/`fromPayload`: viaja en el cobro
  y en los reintentos de la cola.
- `VentasRepository.createSale`: valida la clasificación **antes** de reservar
  el intento; un rechazo `ECF_LINE_CLASSIFICATION_UNCONFIRMED` del servidor
  elimina exactamente ese intento y muestra «Selecciona Producto o Servicio…».
  Una interrupción incierta conserva el intento para revisión.
- `_applyRecoveryAction`: restaura clasificación, comprobante, cliente fiscal,
  vencimiento y precio original de cada línea al recuperar un intento.
- `ecfResolvePreselection`: si el vendedor eligió E31/E32 y ese tipo deja de
  estar disponible, el cobro se detiene con aviso; nunca se sustituye por
  Normal en silencio.
- Reintento de cola (`_createSaleSyncType`): reenvía `sequenceDueDate` para
  conservar el vencimiento E31 original.

## Evidencias ejecutadas (2026-12-07)

| Comprobación | Resultado |
| --- | --- |
| `flutter analyze` | Sin incidencias |
| `flutter test test/modules/cotizaciones test/modules/ventas test/features/offline` | 482 pruebas PASS |
| `flutter build web --release` | PASS |
| `npx tsc -p tsconfig.build.json --noEmit` (API) | EXIT 0 |
| `npx jest --runInBand --testPathPatterns="src/sales/.*\.spec\.ts$"` | 15 suites / 166 pruebas PASS |
| `create-sale-manual-item.spec.ts` | 4 pruebas PASS (antes fallaba al importar) |
| `manual-item-classification.util.spec.ts` | 7 pruebas PASS |
| `sale_attempt_durability_test.dart` | 16 pruebas PASS (incluye la nueva) |

Pruebas nuevas relevantes:

- La venta rápida arranca en Producto y envía `PRODUCT` sin tocar el switch;
  al activarlo envía `SERVICE`.
- `PRODUCT` y `SERVICE` sobreviven a `toMap`/`fromMap`, a `toPayload`/
  `fromPayload` y a la decisión de inventario (que queda en `false`).
- Un ticket E31 explícito se mantiene si E31 está disponible y se **bloquea**
  (no pasa a Normal) si desaparece.
- Tickets antiguos conservan la clasificación desconocida.
- Un E31 con una partida manual sin clasificar se detiene **antes** de reservar
  el intento: cero peticiones al servidor y cero pendientes locales.

## Verificación de punta a punta del dato fiscal

- La venta guarda `itemTypeSnapshot` en cada partida (`sales.service.ts`).
- Antes de preparar el comprobante, `ecf-sale-fiscal.adapter.ts` vuelve a
  comprobar la clasificación (congelada o supervisada) y bloquea con
  `ECF_LINE_CLASSIFICATION_UNCONFIRMED` si falta: segunda compuerta, no se
  adivina.
- `dosa-sale-to-json-postgres.integration-spec.ts` verifica que `PRODUCT` y
  `SERVICE` llegan al JSON que se envía a DOSA (DGII).
- Un intento con estado `requires_action` no es reintentable automáticamente
  (`isAutomaticallyRetryable` solo acepta `pending`/`error`), así que la venta
  normal de RD$23,300 no se recobra sola.

### No ejecutado (y por qué)

- `test/core`: los cambios no tocan `lib/core`; se intentó añadir a la batería
  pero un `flutter_tester` huérfano bloqueó el artefacto nativo de build y se
  abortó. No se declara ejecutada.
- Los specs `*-postgres.integration-spec.ts` requieren `ECF_POSTGRES_UAT=true`
  y una base UAT propia. No se ejecutaron para no tocar datos compartidos. Su
  cobertura está descrita arriba y las reglas equivalentes se validaron con
  pruebas unitarias y de repositorio.

### Límite conocido

- Una cotización guardada **en el servidor** no almacena la clasificación
  (no hay columna y no se añaden migraciones en esta tarea). Al reabrirla se
  vuelve a pedir antes de cobrar con e-CF; nunca se deduce ni se inventa. El
  ticket local del POS sí la conserva.

## Límites y pendientes

- No se tocó la base de datos, ni ventas, ni pagos, ni comprobantes emitidos.
- La venta normal de RD$23,300 y los intentos previos requieren una revisión
  separada; esta corrección no los convierte ni los recobra.
- No hay commit, push, merge ni despliegue. La aplicación instalada todavía no
  contiene la corrección.
- El árbol de trabajo contiene además la corrección del PDF de cotizaciones
  (ya validada en `QUOTE_PDF_DISCOUNT_20261206.md`); conviene separarlas en
  commits distintos antes de integrar.

## Veredicto

### Revisión independiente posterior — 2026-12-07

Se contrastó el informe anterior con el árbol actual y se ejecutaron las
pruebas pendientes sobre el contenedor local propio
`fullpos-ecf-manual-20261207`, PostgreSQL en loopback:55500,
base `fullpos_ecf_ephemeral_test`. No se usó la base de producción.

- La primera ejecución reprodujo 19 PASS y 1 FAIL: el nuevo escenario de
  venta NORMAL no habilitaba `allowSalesWithoutEcf` en su fixture. Se corrigió
  exclusivamente la configuración de esa empresa sintética; no se relajó
  ninguna barrera productiva.
- Se amplió la prueba de PRODUCT/SERVICE manuales para leer la venta
  persistida con el adaptador real y mapearla al JSON fiscal real:
  `indicadorBienoServicio` vale 1 para PRODUCT y 2 para SERVICE. También se
  comprueba que no se crea ningún intento SEND_TO_PROVIDER.
- Resultado final: 20/20 pruebas PostgreSQL PASS (preparación E31/E32,
  concurrencia, idempotencia, permisos, numeración, rollback, manuales y NORMAL).
- Revisión independiente de Flutter: 25/25 PASS en
  `manual_fiscal_item_test.dart`, `sales_auxiliary_panel_test.dart` y
  `sale_attempt_durability_test.dart`.
- Utilidad de emparejamiento y DTO: 11/11 PASS. `npm run api:build`: EXIT 0.
- `flutter analyze --no-pub`: sin incidencias (55.8 s).
- `git diff --check`: EXIT 0.

Estos resultados completan las pruebas locales de PostgreSQL que el informe
original declaraba no ejecutadas. No equivalen a una emisión externa ni a
un despliegue. El backend productivo sigue requiriendo integración y
publicación coordinada con la app. Los pendientes históricos y una venta
NORMAL ya existente no se borran, convierten ni recobran por este cambio.

**GO local** de la corrección e-CF. Pendiente de integración autorizada y de
una prueba manual en un equipo con la empresa afectada, sin repetir el cobro
de RD$23,300.
