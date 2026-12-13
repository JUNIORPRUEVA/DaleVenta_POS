# Devoluciones parciales y E34 — corrección local, 2026-12-12

## Alcance y autorización

El propietario autorizó resolver los dos hallazgos de la auditoría independiente.
Worktree `C:/t/fp-fiscal-wire-20261212`, rama `agent/fiscal-wire-20261212`.
Checkpoint previo por archivo: `.uat/refund-fix-baseline`,87 archivos conservados.
Plan: `.uat/REFUND_FIX_PLAN.md`. No hay commit/push/PR, migración compartida,
publicación, reinicio, emisión real, impresión o datos productivos modificados.

## Corrección

1. `refund-money-allocation.ts` calcula importes POSITIVOS de la nueva devolución
   desde cantidades/importes originales y lo efectivamente devuelto. El total,
   costo, bruto y descuento comercial de línea usan redondeo acumulado menos
   lo ya registrado; al devolver la última cantidad cierran el remanente.
2. El impuesto se reparte por tasa. Se conserva el impuesto total original del
   grupo, se exige conciliación de la nueva devolución Y del saldo restante a la
   tolerancia interna por tasa ya existente. Centavos se distribuyen de forma
   determinista, sin cantidades negativas ni impuesto superior al importe. No
   se amplía epsilon ni se cambia el tipo impositivo ni el total del cliente.
3. SalesService mantiene la validación de cantidades/permisos y el bloqueo de
   venta. Cantidades y todos los importes previos se agregan con el filtro de
   empresa, venta origen, tipo refund y no eliminado, dentro de esa transacción.
   Cada nuevo asiento cumple total=base+exento+impuesto. El replay conserva la
   devolución existente; excesos de cantidad siguen rechazados.
4. Históricos con subtotalSold neto pueden usar base+exento+impuesto como importe
   original bruto sólo si la suma de todas las partidas prueba exactamente la
   cabecera pagada. No se reescriben históricos ni se inventa un pago faltante.
   Un remanente contradictorio se rechaza antes de guardar otra devolución.
5. La preparación E34 vinculada recibe el ID de la devolución como TERCER
   argumento interno, no como DTO HTTP. Verifica empresa, factura original,
   clase refund, signos y clave de idempotencia; lee las partidas persistidas.
   La identidad interna de cada SaleItem evita emparejar por orden de consultas
   cuyos createdAt empaten. Ese ID no sale en el JSON fiscal del proveedor.
6. La nota usa las bases/impuestos/total de esa devolución, sin volver a repartir
   por otra ruta. Las líneas parciales expresan el importe NETO acreditado con
   un precio fiscal representable y descuento0; no cambian el precio ni el
   descuento comercial guardados en la venta original. Esto elimina el descuento
   ficticio de redondeo que llevaba una partida gratuita a base−0.01.
7. Un retorno de sólo cantidades con todos sus importes en cero conserva su
   registro financiero/inventario. No intenta una E34 cero, prohibida por el
   contrato interno, ni marca un pendiente falso. Las notas desconocidas o
   resultados fiscales pendientes de verdad siguen protegidos.

## Pruebas del defecto y resultados

- La prueba nueva de partida gratuita falló antes: esperaba100.00 y recibía99.99.
  Tras la corrección valida/mapea la nota100.00 sin base negativa.
- PostgreSQL real: original346.84/base299.00/ITBIS47.84 produce devoluciones
 115.61,115.62,115.61; bases99.66,99.68,99.66 e impuestos15.95,15.94,15.95.
  Totales acumulados346.84/base299.00/ITBIS47.84. El intento adicional se rechaza;
  los replays no crean filas ni movimientos adicionales.
- En la suite E34 se siembra un original aceptado SINTÉTICO con evidencia
  `uat://synthetic-not-dgii/…`. Se crean realmente las tres notas y reservas
  locales, cada una exactamente igual al asiento de su devolución; suman346.84.
  Es simulación local de elegibilidad, no aceptación real DGII. Cero envíos.
- Artículo2×0.29 completamente descontado más uno de100: devolución parcial
  de100.00 y reserva E34 de100.00; devolver luego la última unidad gratuita
  registra0 sin otra nota ni ecfCreditPending.
- Otro tenant no puede adjuntar su devolución a la nota del tenant actual.
- Reparto puro:252 escenarios de cantidades3/5/7, precios fraccionarios y altos,
  ambas tasas/modos y descuentos;15 mezclas de tasa/exentos con diferente orden.
  Las cantidades finales cierran el total y el impuesto del grupo original.
- Matriz ampliada:5215 originales positivos de6000 entradas;0 fallos de emisión
  E31/E32 o devolución total;0 diferencias entre nota parcial e importe financiero;
 0 errores inesperados de mapeo parcial.44 solicitudes de crédito parcial de cero
  reciben el rechazo esperado en el núcleo; la ruta financiera no abre pendientes
  E34 para esos retornos de importe cero.785 entradas de total cero se excluyen.
  Los42 vectores de devoluciones repetidas del sondeo también cierran, frente
  a12 diferencias de la fórmula antigua. No es una estimación de incidencia real.

## Comandos ejecutados

| Comando | Resultado / evidencia |
| --- | --- |
| `npm run api:build` | PASS; `.uat/refund-api-build.log` |
| `npm --workspace apps/api test` |3437 PASS,729 omitidas por gates; `.uat/refund-backend-final.log` |
| `python .uat/run_refund_regression.py` |171 PASS,5 suites PostgreSQL; `.uat/refund-postgres/ecf-refund-postgress.log` |
| `node .uat/refund-ledger-audit.cjs` | Servicio real y DB local: suma346.84,0 envíos; `.uat/refund-ledger-audit.json` |
| `node .uat/final-independent-audit.cjs` | Matriz posterior; `.uat/refund-fixed-matrix.json` |
| `flutter test --no-pub test/modules/ventas/sale_attempt_durability_test.dart test/modules/ventas/checkout_cash_recovery_test.dart test/core/offline/recovery_strong_check_test.dart test/core/offline/sale_attempt_reconciliation_test.dart --concurrency=1 --reporter expanded` |85 PASS; `.uat/refund-client-regression.log` |
| `python .uat/run_wire_http.py` |46 PASS,3 suites HTTP reales contra bases efímeras/proveedor simulado; `.uat/wire-http/http-regression.log` |
| `npm --workspace apps/api test -- --runTestsByPath src/common/utils/refund-money-allocation.spec.ts src/ecf/documents/ecf-credit-note.policy.spec.ts src/ecf/pos/ecf-outbound-financial-consistency.spec.ts src/sales/sales.service.inventory-optional.spec.ts` |57 PASS tras revisar delta; `.uat/refund-after-diff.log` |
| `git diff --check` | PASS |

El runner PostgreSQL verifica owner, tmpfs, base efímera y binding127.0.0.1:56712.
Sólo aplica las migraciones existentes en ese contenedor local desechable. Este
delta no añade migración. Las suites PostgreSQL se ejecutan aparte de los gates,
sin presentar las729 omisiones generales como pruebas aprobadas.

## Incidencias intermedias

El test de inventario usaba una cabecera pagada80, pero dos partidas con base40
e impuesto7.20 cada una. Era incoherente y el reparto lo rechazó. La fixture ahora
conserva los subtotales netos históricos y declara la cabecera correcta94.40:
prueba esa compatibilidad sin reducir las comprobaciones de inventario.

## Límites y siguiente fase

Los datos y notas anteriores no se reparan ni se reenvían. Un saldo histórico
incoherente requiere revisión supervisada; no se libera un resultado externo
desconocido. No se cambia la publicación156 ni se generan nuevos instaladores.
Falta integración controlada y despliegue autorizado, así como aceptación fiscal
externa e impresión física donde corresponda. El GO local es acotado a estos
casos y sus regresiones, no una garantía de ausencia absoluta de otros defectos.

Revisión final:15 archivos de esta fase,6 funcionales,5 de pruebas y4 de
documentación, sin cambios Flutter, contratos HTTP, dependencias o migraciones.
Listado/delta en `.uat/refund-changed-files.json` y `.uat/refund-delta.patch`.

**GO local para integración de estos dos arreglos y sus regresiones.** No implica
publicación, despliegue ni aceptación externa de las notas sintéticas.
