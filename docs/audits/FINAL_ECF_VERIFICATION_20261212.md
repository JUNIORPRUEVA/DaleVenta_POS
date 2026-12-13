# Última comprobación del candidato fiscal — 12/12/2026

Actualización posterior: V01–V06 fueron corregidos y validados localmente.
Este informe conserva la evidencia original de los defectos. El estado vigente,
las regresiones y los límites de producción están en
`docs/audits/FINAL_ECF_FIX_20261212.md`; no interpretar el NO-GO histórico de
esta auditoría como hallazgos aún abiertos ni como un despliegue realizado.

## Conclusión

**NO-GO para declarar listo el flujo completo.** La comprobación ampliada
encontró casos que las regresiones anteriores no cubrían. No se afirma que haya
habido incidentes reales: todas las reproducciones son sintéticas/locales.
El GO anterior queda limitado a sus escenarios; no acredita estas combinaciones.

Esta pasada es verificación de sólo lectura del producto. Se añadieron harnesses
ignorados y este informe, sin corregir código, modificar datos reales, publicar,
emitir comprobantes ni ejecutar operaciones del negocio.

## V01 — Alta: una nota concurrente puede restaurar totales anteriores

Reproducción PostgreSQL real y determinista, sin simular datos:

1. Cotización inicial: total106.20, base90, impuesto16.20, descuento10, utilidad40.
2. Una actualización de nota lee ese estado y queda detenida tras el SELECT.
3. Otra petición cambia descuento a20 y confirma total94.40, base80,
   impuesto14.40 y utilidad30; cabecera y partida son coherentes.
4. La nota continúa y confirma cabecera antigua106.20/descuento10, pero la
   partida conserva94.40/descuento20, base80 e impuesto14.40.

El ID de la partida y costo50 se conservan. Se confirmó la inconsistencia en
filas persistidas. No se ejecutó un cobro basado en ese documento incoherente.

Fuente: `apps/api/src/cotizaciones/cotizaciones.service.ts:939` lee antes de la
transacción; `:1131` inicia la escritura y `:1154` actualiza también campos
financieros cuando sólo cambia la nota, usando el estado anterior.

Otra carrera, descuento después de sustituir partidas, devuelve Prisma `P2025`
sin conflicto de negocio tipado. El rollback conserva correctamente total224.20.
Dos cambios de descuento sin sustituir partidas mantuvieron coherencia.

Recomendación: actualizar sólo los campos solicitados en ediciones no
financieras y proteger la versión del documento en ediciones financieras.
El bloqueo de conversión a venta no serializa por sí solo todas las ediciones.

## V02 — Media: reintentos idénticos pueden rechazarse incorrectamente

Se compararon los normalizadores y el matcher reales compilados de ROOT,
sin base de datos ni red:

| Solicitud aceptada/normalizada al crear | Dato persistido o posterior | Reintento |
| --- | --- | --- |
| Descuento999 sobre base100 | Descuento limitado a100, total0 | Compara999 contra100 y devuelve409 |
| Efectivo indicado1 para total100 | La normalización guarda100 | Compara1 contra100 y devuelve409 |
| Crédito indicado0, abono10, total100 | Crédito calculado90 | Compara0 contra90 y devuelve409 |
| Pago inicial10 y abono posterior20 | El campo de efectivo acumulado pasa a30 | Repetir el pago inicial10 devuelve409 |

Estos valores se comprobaron con funciones reales de cálculo, normalización y
comparación; no representan cuatro cobros ejecutados en PostgreSQL. La app
actual normalmente envía valores ya normalizados, por lo que no se afirma que
todos estos caminos se presenten en el flujo móvil habitual.

Además, eliminar una cotización deja su venta disponible pero el servicio exige
la cotización antes de buscar por `clientRequestId`: replay400 y cero consultas
de la venta original, confirmado mediante el servicio real con repositorios
instrumentados. No se demostró otra venta ni eliminación de la original.

Fuentes: `sales.service.ts:323,339,1623,3635,4158` bajo `apps/api/src/sales/`;
`cotizaciones.service.ts:1232` permite eliminar la cotización.

Recomendación: definir identidad inmutable del intento inicial y comparar con
la normalización efectiva de creación, sin utilizar acumulados posteriores de
crédito. Buscar la operación confirmada antes de exigir que exista el origen
actual; conservar compatibilidad y no inventar una identidad histórica perdida.

## V03 — Media: precio original no forma parte de la identidad del replay

Cambiar `originalUnitPriceSnapshot`100→120 manteniendo precio final100, total100
y descuento general0 se acepta como replay. No modifica ni duplica la venta;
queda incompleta la comprobación de contenido. Fuente: firma de partidas de
`apps/api/src/sales/sales.service.ts:261`.

Recomendación: incluir la referencia comercial cuando el cliente la declaró,
con compatibilidad explícita para solicitudes antiguas que la omitían.

## V04 — Media: la fila editable puede mostrar un importe fiscal anterior

Widget real: partida con precio100 y snapshot118. Al cambiar tasa18%→16%,
el pie queda base100 + impuesto16 = total116, mientras la fila muestra118.
El checkout toma116; no se demostró sobrecobro. La protección F06 contra
confirmar un total modificado en el diálogo sigue siendo independiente.

Fuentes: `cotizacion_models.dart:93` prioriza snapshot; en
`cotizaciones_screen.dart:752` cambia configuración y `:20123,20959,20976`
las filas siguen usando `item.total`. Rutas bajo
`apps/fulltech_app/lib/modules/cotizaciones/`.

Recomendación: la vista editable debe usar el cálculo vigente para mostrar la
partida sin modificar snapshots de documentos históricos.

## V05 — Media: nueve repartos por partida aún difieren en un centavo

Se compararon **12000 escenarios deterministas nuevos**, incluyendo impuestos
mixtos, exenciones, cantidades fraccionarias, descuentos por línea/generales,
descuento100% e importes grandes dentro del rango comercial usado.

**11991 coincidencias completas; 9 diferencias por partida. Ninguna diferencia
de cabecera o total final** en esos12000 casos. Las diferencias son distribución
de base e ITBIS entre filas, no nueve cobros globales erróneos demostrados.

Ejemplo: en dos partidas con impuesto incluido16%, API asigna bases180.91 y99.90;
app180.90 y99.91. El impuesto se desplaza inversamente un centavo y conserva
el total. La API ordena restos de una división Decimal finita; Flutter utiliza
fracciones exactas y desempate por índice. El reparto general de descuentos ya
fue hecho exacto, pero el de bases de ITBIS incluido sigue usando otro criterio.

Fuente: `apps/api/src/tax/tax-calculation.service.ts:256,277`.
Recomendación: comparar también estos restos de forma racional exacta, sin
ensanchar tolerancias ni recalcular documentos guardados.

## V06 — Baja/media: el límite de credenciales puede omitir el PIN necesario

Transporte Dio real con adapter falso: ocho scopes anteriores más `applyDiscounts`
vigente como noveno. Hay nueve grants en memoria, pero `.take(8)` envía sólo
los anteriores y omite el descuento. La comprobación local considera que está
autorizado; el servidor puede rechazar por faltar ese PIN. No demuestra
escalada de permisos ni duplicación de ventas.

Fuente: `apps/fulltech_app/lib/core/auth/auth_repository.dart:103`.
Recomendación: priorizar los permisos específicos de la operación actual y
limitar/reemplazar de forma explícita los grants acumulados.

## Evidencia y comprobaciones que sí pasaron

- ROOT: `node .uat/final-tax-vectors.cjs` y
  `flutter test --no-pub --dart-define=API_BASE_URL=http://127.0.0.1:49999 .uat/final_tax_comparison_test.dart --concurrency=1`.
  La expectativa de igualdad falla por9 casos; evidencia
  `.uat/final-tax-comparison.log`, `.uat/final-tax-differences.json` y vectores.
- PostgreSQL aislado en `C:/t/fp-ecf-regression-20261212`:
  17 regresiones de cotización +3 observaciones de concurrencia ejecutadas.
  PASS de las observaciones significa reproducción del defecto, no corrección.
  Evidencia copiada a ROOT: `.uat/final-quote-concurrency-observations.jsonl`.
- Node compilado actual: `.uat/final-replay-semantics.cjs` y
  `.uat/final-quote-deletion-replay.cjs` en ROOT; copias de los harnesses del
  worktree de autorización. Sin consultas reales ni red.
- Flutter de verificación en worktree propio:23 comprobaciones adicionales PASS
  de herencia/null/cero, históricos, migración sintética SQLite, descuento100%
  y restauración de precio manual tras error mayorista. La prueba de fila
  desactualizada falla como reproducción. Logs en
  `C:/t/fp-ecf-auth-pricing-20261212/apps/fulltech_app/.uat/`:
  `final-model-review-results.log`, `snapshot-consistency-review-results.log`.
- Capacidad de PIN verificada en
  `C:/t/fp-ecf-pin-20261212/apps/fulltech_app/.uat/admin_bundle_capacity_test.dart`.
- La regresión PostgreSQL permanente se repite en ROOT mediante
  `python .uat/run_discount_regression.py`; resultado separado de estas nuevas
  reproducciones en `.uat/postgres-regression/ecf-postgres-regressions.log`.
- `git diff --check`: PASS. No se modificó código del producto en esta pasada.

## Decisión

Priorizar V01 y V02; después V03–V06. Las protecciones anteriores tienen pruebas
útiles, pero esas pruebas no cubrían estas combinaciones y no bastan para una
garantía universal. El candidato completo sigue necesitando corrección y
regresión adicional antes de publicación; emisión externa e impresión física
continúan sin acreditarse.
