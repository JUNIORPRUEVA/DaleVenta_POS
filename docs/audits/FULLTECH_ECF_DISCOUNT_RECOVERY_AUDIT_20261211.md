# Auditoría: factura fiscal con descuento y recuperación

Fecha: 2026-12-11. Fase: AUDIT / PLAN. Sin cambios de negocio ni escrituras
productivas. Rama de trabajo: `agent/ticket-vacio-hotfix-20261211`.

## Hechos verificados

1. Consulta Prisma dentro de una transacción `SET TRANSACTION READ ONLY`,
   limitada a FULLTECH por su identidad fiscal: la venta de RD$23,300 del
   11 de diciembre tiene documento E31 productivo DGII_ACCEPTED,
   `E310000000003`.
2. Hay tres revisiones de RD$22,000 (16:46, 16:59 y 17:00, UTC-4), una resuelta
   como no realizada y dos abiertas. No se encontró una venta ni un documento
   electrónico registrado por esos tres intentos. No se modificaron revisiones.
3. El log del backend contiene exactamente tres rechazos
   `ECF_SALE_TOTALS_MISMATCH`, con mensaje de divergencia en `discountAmount`,
   coincidentes con la serie de intentos. No hay evidencia de rechazo DGII de
   esos intentos: la preparación local revierte la transacción antes del envío.
4. SQLite se consultó mediante URI `mode=ro` y `PRAGMA query_only=ON`, filtrando
   la empresa. Los dos intentos posteriores contienen nueve partidas, bruto
   RD$24,250, descuento general RD$2,250 y esperado RD$22,000. Tienen identidades
   de ticket diferentes. Esto descarta atribuirlos simplemente a reutilizar el
   ticket de RD$23,300. El primer intento tenía otros precios/descuento.

## Causa en el código

- `sales.service.ts` separa correctamente el descuento comercial por artículo
  del descuento general, para no confundir la presentación del PDF. Guarda
  `Sale.discountAmount` incluyendo ambos, pero `SaleItem.lineDiscountAmount`
  conserva sólo el comercial.
- `ecf-sale-fiscal.adapter.ts` pasa ambos valores directamente a
  `reconcileSaleTotals`, que exige que el descuento de cabecera sea igual a la
  suma de los descuentos de partidas. Con descuento general, esa comparación
  mezcla dos conceptos diferentes y rechaza la preparación fiscal.
- La preparación ocurre dentro de la transacción de venta; su rechazo revierte
  también venta, stock y numeración. No es un fallo de envío posterior al commit.
- `sale_outcome.dart` no incluye `ECF_SALE_TOTALS_MISMATCH` en los rechazos
  definitivos auditados, de modo que ese 409 conserva el intento como incierto.
  No se deben convertir TODOS los 409 en rechazos definitivos.

## Reproducción local ejecutada

Se cargaron mediante TypeScript `transpileModule` las clases reales de esta rama
en memoria, usando las dependencias instaladas del repositorio principal sólo
para lectura. No se inició API, no hubo base de datos ni llamadas externas.

- Nueve importes ficticios: 3500, 1500, 7500, 2500, 4900, 900, 250, 500, 2700.
- ITBIS incluido 18%, sin descuento general: reconciliación PASS.
- Mismos importes con descuento general 2250 y snapshot comercial por línea:
  reproduce `ECF_SALE_TOTALS_MISMATCH (discountAmount)`.
- Control usando los descuentos fiscales calculados: reconciliación PASS.
  Esto demuestra el desacuerdo de conceptos, no constituye todavía una solución
  completa de SalesService ni una prueba PostgreSQL de extremo a extremo.
- Además, el cálculo actual devuelve descuento 2250.02 y total 21999.98 por
  redondear cada reparto de manera independiente. El reparto debe conservar
  exactamente los 2250 solicitados; no se debe ocultar ampliando tolerancias.

## Observación secundaria de recuperación

En la ventana de logs consultada hay 285 respuestas de límite de verificaciones
seguidas. Existen antes del primer intento de RD$22,000: no se atribuyen como
causa de su rechazo fiscal. Debe auditarse el ritmo de consultas, exclusión de
consultas simultáneas y respeto de Retry-After para evitar saturación y ruido.

## Plan mínimo de implementación y validación

1. Reproducir en pruebas de regresión del servicio de impuestos y de la venta
   fiscal transaccional los descuentos generales, comerciales y su combinación.
2. Repartir centavos del descuento de forma determinista, conservando los
   importes originales y la coherencia de base, ITBIS y total. Cubrir precios con
   impuesto incluido/adicional, exentos, distintas tasas y cantidades decimales.
3. Adaptar la proyección fiscal a la separación comercial/general SIN revertir
   el arreglo del PDF, sin inventar descuentos y sin eliminar la reconciliación.
4. Clasificar únicamente los códigos comprobados como revertidos antes del
   commit. Conservar recuperación para timeout, respuestas ambiguas y fallos
   externos posteriores al commit. Probar que el ticket queda editable ante
   rechazo definitivo y que no se duplican cobros entre equipos.
5. Verificar el ritmo de recuperación y la resolución de los pendientes antiguos
   por el flujo autorizado; no borrar filas manualmente ni reenviar intentos.
6. Pruebas backend, PostgreSQL local aislado, Flutter de cobro/recuperación/PDF y
   compilaciones. Luego revisión del diff y pruebas funcionales con datos ficticios.

No se emite factura real de prueba ni se cambia producción. Las revisiones reales
de RD$22,000 permanecen intactas. El alcance requiere una fase de implementación
financiera revisada conforme a AGENTS.md §6 antes de publicar.

## Implementación local autorizada

- `tax-calculation.service.ts`: reparto del descuento general por centavos y
  restos mayores, con desempate estable. Conserva exactamente el importe
  solicitado, sin ampliar tolerancias ni cambiar valores históricos.
- `ecf-sale-fiscal.adapter.ts`: reconstruye el descuento fiscal completo desde
  importes congelados cuando las líneas sólo contienen el descuento comercial.
  Conserva el formato anterior cuando su suma ya coincide con el encabezado.
  La reconciliación estricta sigue rechazando datos incoherentes.
- PostgreSQL reveló un segundo desacuerdo: los totales comerciales de ITBIS
  incluido se redondean por tasa y los validadores/mapeadores fiscales sumaban
  impuestos redondeados por partida. Se alineó el núcleo fiscal y ambos
  mapeadores al cálculo sobre la base agregada de cada tasa. La tolerancia no
  se modificó y una diferencia real sigue bloqueando la preparación.
- `sale_outcome.dart`: sólo `ECF_SALE_TOTALS_MISMATCH`, comprobado dentro de la
  transacción local, se añade a los rechazos definitivos. El repositorio conserva
  la evidencia y libera el intento mediante la resolución atómica existente.
  Mensaje: «No se registró la venta. Revisa el descuento y los importes antes de
  volver a cobrar.» Timeout, 5xx, conflictos de identidad y fallos posteriores
  al commit siguen requiriendo comprobación; no se reenvían ciegamente.

## Evidencia de validación local

- `npm run api:build`: PASS.
- Regresión backend de impuestos, ventas y e-CF: 146 suites / 1874 pruebas PASS;
  39 suites / 482 pruebas omitidas por sus condiciones de ejecución. No se
  presentan como verificadas. Los dos grupos PostgreSQL relevantes se ejecutan
  aparte con su habilitación explícita.
- PostgreSQL real **local y aislado**, puerto loopback 56711, base
  `fullpos_ecf_ephemeral_test`, contenedor propio con tmpfs: 69 pruebas PASS.
  Incluye E31/E32 de 22000, descuento general de 2250, ITBIS incluido/adicional,
  sin descuento, combinación comercial/general y snapshots históricos sin
  modificaciones. Comprueba idempotencia, aislamiento, concurrencia y rollback.
- Un rechazo fiscal de totales inyectado en el servicio real deja cero ventas,
  movimientos y documentos; conserva la secuencia y el ticket abierto. Al
  corregirlo, el mismo ticket produce una única venta fiscal al reintentarlo.
- No hubo tráfico hacia DGII/proveedor ni comprobantes reales en estas pruebas.
- Análisis Dart de repositorio de ventas, clasificador, impresión y sus pruebas:
  PASS, sin incidencias.
- Pantalla de recuperación: 15 pruebas widget PASS. Comprueban resolución
  auditada, ticket liberado, conservación ante ambigüedad y prohibición de
  descartar o repetir una venta confirmada durante la revisión. Son pruebas
  locales con dependencias controladas, no acciones sobre cuentas reales.
- `flutter build web --debug --no-pub` con los mismos dart-defines oficiales
  usados en la ejecución local: PASS (91.4 s). Artefacto de comprobación local,
  sin publicar. Advertencias del dry-run opcional WASM en dependencias `image`
  y `socket_io_common`; la compilación web JavaScript solicitada finaliza en 0.
- Regresión Flutter final secuencial: 978 pruebas PASS / 5 omitidas explícitas
  (`.uat-discount-flutter-regression-final.log`). Incluye ventas, cola offline,
  recuperación, cotizaciones/tickets, PDF y todos los renderizadores térmicos.
  Las omitidas requieren UAT externa y no cuentan como verificación real.
- Incidencias de validación conservadas: la primera corrida amplia capturó la
  expectativa nueva del mensaje mientras aún usaba la compilación anterior del
  repositorio; falló ese caso. Un intento de prueba paralelo posterior encontró
  un conflicto de copia de `sqlite3.dll` entre procesos de Flutter. Se dejó
  terminar la primera corrida y se repitió secuencialmente el conjunto completo
  sobre el estado final: 978 PASS, sin fallos. No se redujo la cobertura ni se
  debilitó la expectativa del mensaje para conseguirlo.

## Ritmo de recuperación y límites de la conclusión

La lectura del cliente actual confirma: una sola pasada simultánea del motor,
ámbito empresa/usuario, ninguna consulta cuando no hay intentos, máximo 25 por
pasada, esperas por intento persistidas, `disableRetry` en la consulta HTTP y
respeto de Retry-After. La verificación manual sólo hace una segunda consulta
ante una respuesta genuinamente inconclusa, no ante 401/429 o fallos de red.
Los tests de motor, reconciliación y comprobación fuerte se incluyen en la
regresión Flutter. No se cambió ese mecanismo sin reproducir otro defecto.

Las 285 respuestas limitadas observadas en logs antiguos no prueban por sí
solas qué versión/disparador las produjo. Su causa individual no se declara
resuelta ni se atribuye al descuento. Reducir pendientes falsos elimina nuevas
consultas innecesarias de este rechazo conocido, pero no permite prometer que
nunca habrá límites de servicio ni interrupciones externas.

Los pendientes anteriores de FULLTECH permanecen intactos. No se eliminan por
ausencia de una venta en una consulta: se resuelven con la evidencia y la
decisión autorizada del flujo administrativo existente. Ninguna escritura,
migración, emisión, despliegue o reinicio productivo se realizó en esta fase.

## Archivos de esta corrección

- `apps/api/src/tax/tax-calculation.service.ts`
- `apps/api/src/tax/tax-calculation.service.spec.ts`
- `apps/api/src/ecf/pos/ecf-sale-fiscal.adapter.ts`
- `apps/api/src/ecf/pos/ecf-sale-fiscal.adapter-postgres.integration-spec.ts`
- `apps/api/src/ecf/fiscal-core/ecf-validator.ts`
- `apps/api/src/ecf/fiscal-core/alanube-dom.mapper.ts`
- `apps/api/src/ecf/fiscal-core/ecf-fiscal-core.spec.ts`
- `apps/api/src/ecf/provider/dosa/dosa-ecf.mapper.ts`
- `apps/api/src/sales/sales-ecf-atomic-postgres.integration-spec.ts`
- `apps/fulltech_app/lib/modules/ventas/domain/sale_outcome.dart`
- `apps/fulltech_app/lib/modules/ventas/data/ventas_repository.dart`
- `apps/fulltech_app/test/modules/ventas/sale_outcome_classification_test.dart`
- `apps/fulltech_app/test/modules/ventas/sale_attempt_durability_test.dart`
- Este informe.

Se mantienen, además, las ediciones previas de este mismo worktree que retiran
la leyenda impresa de unidad de medida: cuatro archivos en `lib/core/printing`,
dos pruebas en `test/core/printing` y
`docs/audits/THERMAL_FISCAL_ITEM_READABILITY_20261211.md`. No se descarta ese
trabajo ni los commits previos de sincronización de tickets.

## Resultado de la fase

Implementación local, análisis, compilaciones, regresiones y revisión del diff:
PASS para el caso reproducido y los escenarios enumerados. `git diff --check`
sin errores. Las pruebas comprueban persistencia PostgreSQL real y lógica de
cliente con respuestas controladas; no prueban aceptación externa DGII.

Se detiene antes de publicar los nuevos cambios, conforme a la instrucción del
propietario de revisar antes del PR final. PR #73 sigue en borrador con sus
commits anteriores: esta corrección fiscal y las últimas ediciones del recibo
aún no están comprometidas ni subidas. No se pierde ese trabajo.

Estado de publicación: NO-GO hasta incorporar/revisar estos cambios en el PR,
pasar los controles sobre ese commit y autorizar la fase productiva. La
corrección no está activa en el backend productivo ni en las apps instaladas.

### Ampliación solicitada posteriormente por el propietario

La auditoría adicional de descuentos por artículo/cantidades reprodujo otros
casos no cubiertos por la matriz anterior. Ver
`DISCOUNTS_QUANTITY_EXTENDED_AUDIT_20261211.md`: 15 expectativas backend y tres
widget fallan con evidencia local. El PASS anterior conserva su alcance sobre
los escenarios enumerados, pero NO autoriza publicar el candidato ampliado.
Se mantiene NO-GO hasta corregir y validar esos hallazgos.
