# Corrección de los pendientes de última comprobación

Autorización: corregir V01–V06 de FINAL_ECF_VERIFICATION_20261212.md, con pruebas
locales y proveedores externos deshabilitados. Sin publicación ni datos reales.

Plan: versiones y campos parciales de cotizaciones; identidad de reintento antes
de consultar origen mutable; normalización compartida e instantánea inmutable
del pago inicial; referencia original de precio; presentación editable vigente;
reparto racional de ITBIS incluido; prioridad de scopes requeridos por petición.

Para nuevas ventas se añade `Sale.initialRequestSnapshot` JSON nullable con
datos financieros mínimos de origen/pago inicial. Migración aditiva sin backfill,
aplicada sólo en PostgreSQL tmpfs. Es necesaria para separar un pago inicial de
abonos/devoluciones posteriores y conservar origen aunque se elimine la cotización.
Los clientes no necesitan cambiar su DTO. Históricos sin instantánea mantienen
lectura compatible con ledger; no se inventa ni modifica su origen perdido.

Aceptación: carreras deterministas conservan cabecera/partidas y devuelven
conflicto tipado para edición obsoleta; replays idénticos aceptados antes/después
de abonos/devoluciones/eliminar origen; cambios de identidad rechazados; 12000
comparaciones completas de cabecera y partidas iguales; filas editables alineadas
con el pie sin mutar snapshots; PIN necesario incluido con más de ocho grants.

## Implementación y archivos

| Hallazgo | Corrección | Archivos principales |
| --- | --- | --- |
| V01 | Nota modifica sólo nota bajo bloqueo; edición financiera comprueba versión antes de modificar filas. | `apps/api/src/cotizaciones/cotizaciones.service.ts`, `quote-financial-regression-postgres.integration-spec.ts` |
| V02 | Busca venta confirmada antes del origen mutable; compara pago inicial normalizado y descuento limitado a la base. Conserva evidencia inicial independiente de abonos/devoluciones. | `apps/api/src/sales/sales.service.ts`, `sales-ecf-atomic-postgres.integration-spec.ts`, `apps/api/prisma/schema.prisma`, migración `20261212170000_sale_initial_request_snapshot` |
| V03 | Firma incluye precio original declarado, normalizado según creación. | Servicio y regresión PostgreSQL de ventas anteriores |
| V04 | Filas del carrito editable toman cálculo vigente compartido con el pie; clones de presentación conservan los snapshots fuente. | `apps/fulltech_app/lib/modules/cotizaciones/cotizaciones_screen.dart`, `test/modules/cotizaciones/checkout_financial_snapshot_test.dart` |
| V05 | Reparto de base/ITBIS incluido con restos racionales exactos y desempate por índice. | `apps/api/src/tax/tax-calculation.service.ts`, `tax-calculation.service.spec.ts` |
| V06 | Grants de la operación actual antes de grants ajenos; conserva límite de ocho y consumo sólo de los enviados. | `apps/fulltech_app/lib/core/auth/admin_authorization_session.dart`, `test/core/auth/admin_authorization_transport_test.dart` |

La revisión independiente detectó además el caso legado con descuento heredado5
y cotización eliminada. La omisión original del descuento se conserva como
herencia, sin convertirla en cero. La regresión permanente usa total112.10,
no sólo una cotización sin descuento.

La prueba `billing_ecf_selector_visible_test.dart` presentó intermitencia por
reloj falso e isolate SQLite. Su fixture usa FFI sin isolate únicamente en ese
caso y sustituye esperas fijas por lectura de caché/verificación del tombstone.
Las aserciones de checkout originales permanecen. No modifica producto.

## Evidencia local

- Build API: `npm run api:build`, PASS (`.uat/final-fix-api-build.log`).
- Esquema: `npx prisma validate` con URL sintética loopback, PASS
  (`.uat/final-fix-prisma-validate.log`). No conecta ni migra ese destino.
- Backend completo: 3403 PASS, 710 omitidas por gates de entorno
  (`.uat/final-fix-api-full.log`). No presentar las omitidas como comprobadas.
  La corrección posterior del descuento heredado se verifica adicionalmente en
  PostgreSQL real, junto al resto del alcance.
- PostgreSQL: 138 PASS, cuatro suites, en contenedor de propietario verificado,
  loopback56712 y volumen tmpfs. Migración aditiva PASS únicamente allí
  (`.uat/postgres-regression/`). Proveedores/emisión externa deshabilitados.
- V02: alta normal con efectivo indicado1/normalizado100; descuento999 limitado
  a100/total0; crédito0 normalizado108 con abono inicial10/total118; reintento
  antes/después de abono real20 y devolución real local; origen eliminado con
  descuento heredado. Se ejercitan ventas con snapshot y legado NULL. Una sola
  factura original, sin duplicar stock, abonos ni documentos electrónicos.
- V03: modificar referencia original100→120 devuelve conflicto; repetir original
  devuelve venta existente. Snapshot de versión99 devuelve conflicto tipado y
  no se degrada silenciosamente a legado ni crea otra venta.
- Comparación API/app: 12000 casos, cero diferencias en cabeceras y partidas
  (`.uat/final-fix-tax-comparison.log`); incluye ITBIS agregado/incluido/exento,
  tasas0/16/18, cantidades fraccionarias y descuentos de línea/generales.
- Análisis Flutter de cuatro archivos de producto/regresión: PASS sin problemas
  (`.uat/final-fix-flutter-analyze.log`).
- Flutter integrado final: 499 PASS, cero fallos
  (`.uat/final-fix-flutter-recheck.log`). La ejecución previa tuvo498 PASS y
  un fallo de cierre del fixture SQLite; se corrigió la barrera del fixture y
  se repitió el conjunto completo, conservando las aserciones funcionales.
- Revalidación backend del alcance después del último cambio: 345 PASS,
  110 omitidas por gates; las suites PostgreSQL omitidas allí se ejecutaron
  expresamente en el harness de138 PASS.
- Revisión independiente del borde legado: reproducción original ahora1/1 PASS;
  no requiere otra corrección. Diff-check final PASS.

## Compatibilidad y límites

Columna JSONB nullable, sin backfill/default ni modificación de históricos. DTO
de clientes sin cambios; Flutter ignora campos JSON adicionales. Scoping tenant
y autorización de replay existentes conservados. Un snapshot no nulo inválido
falla cerrado. Los grants temporales no se persisten ni se convierten en permisos
para operaciones nuevas.

Sin snapshot, un FK de origen eliminado ya no permite demostrar su identidad
histórica: se devuelve sólo la venta confirmada por tenant/request y las demás
comprobaciones disponibles. No se inventa ni restaura ese origen, y nunca se
crea otra venta mediante esta compatibilidad.

Antes de publicar el backend se necesita la nueva migración, respaldo y revisión
del destino. Esta tarea no ejecuta esos pasos en entornos compartidos. Tampoco
incluye commit/push, release, despliegue, datos reales, emisiones DGII/DOSA ni
impresión física. Las pruebas acotan los escenarios verificados; no garantizan
ausencia de cualquier defecto futuro.

## Estado final

**GO local para V01–V06.** Los seis hallazgos tienen corrección y evidencia
de regresión, incluida revisión independiente. Este cierre supera el NO-GO
de `FINAL_ECF_VERIFICATION_20261212.md` exclusivamente para esos hallazgos.
**NO-GO para afirmar que ya esté desplegado o aceptado en producción:** faltan
publicación autorizada, aplicación controlada de la migración y aceptación
fiscal/impresión en el entorno correspondiente. No se realizó ninguna de ellas.
