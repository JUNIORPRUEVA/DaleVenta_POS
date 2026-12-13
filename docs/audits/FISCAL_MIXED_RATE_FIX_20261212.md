# Corrección local de tasas mixtas y rechazo recuperable — 2026-12-12

## Alcance y autorización

El propietario pidió corregir F01/F02 de la última auditoría. Se trabaja en
`C:/t/fp-fiscal-wire-20261212`, rama `agent/fiscal-wire-20261212`. El checkpoint de
la fase está en `.uat/cross-rate-baseline`; conserva los82 archivos previos. No se
trabaja sobre el worktree original ni se atribuyen sus cambios heredados.
Plan: `.uat/CROSS_RATE_FIX_PLAN.md`. No se autoriza ni realiza publicación,
commit/push, migración compartida, emisión real, impresión o deploy en esta fase.

## Causa y corrección

El vector mínimo mezcla4 artículos con ITBIS incluido:0.5×33.33 al18%,100×33.33
al16%,7×33.33 al16%,2×0.99 al18%. Total comercial3584.96; base3090.22;
ITBIS494.74. Recalcular el impuesto sobre ambas bases redondeadas produce
494.76. Cada tasa aportaba sólo0.01 de diferencia legítima, pero el límite
global de0.01 rechazaba la suma0.02.

- Nuevas ventas con snapshot inicialv1 transportan `taxAmount` opcional por línea
  en el modelo fiscal interno, derivado de SaleItem ya reconciliado. No se acepta
  del cliente, no cambia el DTO, no se escribe de nuevo la venta y no se agrega
  un campo al cuerpo externo de DOSA/Alanube. Históricos NULL no reciben el campo.
- `declaredEcfTaxes` exige evidencia completa, finita, no negativa, en centavos,
  cero en líneas exentas/tasa cero/no facturables, y suma EXACTA al ITBIS total.
  Cada tasa puede diferir hasta0.01 de su producto base×tasa. No hay un epsilon
  global ampliado: documentos sin evidencia siguen limitados a0.01 global.
- Validador y ambos mapeadores comparten el resumen. El total del cliente se
  conserva; diferencias excesivas dentro de una tasa, evidencia parcial y
  cabeceras alteradas siguen bloqueadas.
- Notas de crédito totales preservan la evidencia original; parciales redondean
  proporcionalmente bases/impuestos originales, como el libro de devoluciones.
  Para el vector, la nota total es3584.96; media cantidad de cada partida da
  1792.49 por redondeo de componentes, no1792.48 como al dividir el total global.
- `EcfDocumentValidationError` identifica fallos del validador. Sólo su captura
  dentro de la preparación transaccional de POST/sales los convierte en400 con
  `ECF_EMISSION_CONTRACT_BLOCKED`. Rollback de venta, caja, inventario, número y
  ticket demostrado. Errores desconocidos no se convierten indiscriminadamente;
  timeouts y resultados posteriores al commit siguen protegidos.

## Evidencia ejecutada

- La prueba permanente del vector falló ANTES de editar el código:2 fallos,
  E31/E32. Se conserva el vector y se verifica también E34 total/parcial y el
  JSON final de ambos proveedores.
- API build PASS: `npm run api:build`, `.uat/cross-rate-api-build.log`.
- Matriz determinista sobre clases compiladas: `node .uat/last-mixed-audit.cjs`;
 1777 carritos positivos,1777 pasan,0 rechazos/discrepancias. Antes9 fallaban.
  Los23 totales cero de1800 entradas no cuentan como ventas.
- Reducción exhaustiva: `node .uat/last-mixed-audit.cjs .uat/last-minimal-cases.json`;
 255 subconjuntos pasan, frente a16 discrepancias antes. Los JSON de esos scripts
  contienen la revalidación posterior, no el fallo histórico.
- PostgreSQL real aislado: `python .uat/run_discount_regression.py`:152 PASS,
 4 suites. Verificación de owner/loopback56712/tmpfs y base efímera exacta por
  launcher; proveedores desactivados. Archivo `.uat/postgres-regression/`.
  Pruebas nuevas: venta E31/E32 real con productos de tasas distintas,
  replay idempotente,400 tipado con rollback completo y reintento del mismo
  ticket, y conservación de errores inesperados. Cero envíos externos.
- Flutter: `flutter test --no-pub test/modules/ventas/sale_outcome_classification_test.dart test/modules/ventas/sale_attempt_durability_test.dart --concurrency=1 --reporter expanded`:55 PASS,
  `.uat/cross-rate-flutter-recovery.log`. No se modificó código Flutter.
- Regresión general: `npm --workspace apps/api test`:3431 PASS y725 omitidas
  por gates,295 suites PASS; `.uat/cross-rate-api-regression.log`. Las152 pruebas
  PostgreSQL y46 HTTP se ejecutaron expresamente fuera de esos gates; no se
  presentan todas las omisiones como ejecutadas.
- HTTP real/JWT/PostgreSQL: `python .uat/run_wire_http.py`:46 PASS en3 suites,
  `.uat/wire-http/http-regression.log`. Incluye proveedor HTTP simulado local,
  aislamiento y compatibilidad; no demuestra aceptación externa. La prueba nueva
  del400/rollback se ejecuta directamente sobre SalesService y PostgreSQL, no
  se atribuye como una nueva prueba POST/sales por HTTP de ese caso concreto.
- Revalidación tras revisar el delta: `npm --workspace apps/api test -- --runTestsByPath src/ecf/fiscal-core/ecf-tax-summary.spec.ts src/ecf/pos/ecf-outbound-financial-consistency.spec.ts src/ecf/documents/ecf-credit-note.policy.spec.ts src/ecf/fiscal-core/ecf-fiscal-core.spec.ts src/ecf/provider/dosa/dosa-ecf.spec.ts src/ecf/provider/dosa/dosa-emission.barrier.spec.ts`:125 PASS,
  `.uat/cross-rate-after-diff.log`.
- `git diff --check`:PASS. Revisión del delta respecto al checkpoint por archivo;
 16 archivos propios de fase (9 funcionales,3 pruebas,4 documentación), sin
  dependencias nuevas, contratos públicos cambiados ni migración adicional.

## Incidencias intermedias documentadas

- La primera expectativa de una nota parcial dividía el total global por dos.
  Se contrastó con el libro real de devoluciones, que redondea cada base e impuesto
  original:1792.49. Se añadió comprobación independiente de esos componentes.
- La primera fixture PostgreSQL enviaba tasas distintas en partidas manuales.
  Esa entrada no fija el impuesto: manda la tasa de la empresa. Se sustituyó por
  productos configurados de verdad al16%/18%, con unidad decimal e inventario
  desactivado para esas partidas sintéticas; sin debilitar aserciones monetarias.

## Límites

Las matrices son sintéticas y no estiman la frecuencia productiva. Se demuestra
la corrección de los casos reproducidos, no ausencia absoluta de defectos.
No se comprueba aceptación real DOSA/DGII ni impresión física. La migración
heredada de snapshot sigue pendiente de un futuro despliegue autorizado; este
delta no añade migración ni requiere campos nuevos en clientes instalados.

**GO local para revisión/integración de la corrección F01/F02.** No implica
despliegue, aceptación fiscal productiva ni publicación. El siguiente paso es
integrar el conjunto preservado y repetir los controles de la rama destino antes
de un despliegue autorizado. Los pendientes históricos no se eliminan ni reenvían
automáticamente mediante este cambio.
