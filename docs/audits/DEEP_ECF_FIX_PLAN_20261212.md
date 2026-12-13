# Corrección de los 14 hallazgos — ejecución local autorizada

El propietario autoriza corregir y validar todos los hallazgos de
DEEP_ECF_LOCAL_AUDIT_20261212.md. No incluye publicación, emisión externa,
reparación histórica ni datos productivos. Se conserva el candidato anterior.

Plan: F01/F02 exclusividad transaccional y tenant; F03/F07/F08/F09 coherencia
financiera de cotizaciones; F04/F05 decimal exacto y tasa cero; F06/F10 importe
estable de pago y desglose; F11/F12 grants temporales y replay autorizado;
F13/F14 identidad completa de operación y recuperación. Validar con pruebas
permanentes que antes reproducían defectos, PostgreSQL desechable, vectores
cruzados app/API, widgets de pago, permisos y regresión. No ampliar tolerancias.

Escritor principal: C:/t/fp-ecf-discounts-20261212. Delegaciones en worktrees
propios, integración selectiva: cotizaciones API; calculador/modelos/SQLite/PDF
Flutter; autorización API/Flutter. Principal conserva SalesService y pantalla.

Aceptación: una cotización no crea dos ventas, ningún vínculo ajeno; todos los
importes y snapshots nuevos concilian; histórico intacto; cero explícito y
herencia diferentes; diálogo no confirma importes obsoletos; grants limitados a
su scope/principal; replay no cambia contenido ni inventa éxitos de otra identidad.

## Resultado de implementación

| Hallazgo | Corrección local | Evidencia permanente principal |
| --- | --- | --- |
| F01 | Bloqueo por fila de cotización dentro de la transacción, segunda comprobación de conversión y detección de edición concurrente. | `sales-ecf-atomic-postgres.integration-spec.ts`: solicitudes simultáneas NORMAL/E31 dejan una venta, un movimiento y una sola numeración. |
| F02 | Cliente validado por empresa y estado antes de preparar y dentro de la transacción de actualización. | `quote-financial-regression-postgres.integration-spec.ts`: cliente ajeno/eliminado rechazado, cotización intacta. |
| F03 | Edición parcial de descuento actualiza cabecera y todos los snapshots, preservando IDs y costos; venta normal también bloquea cotizaciones históricas incoherentes. | Regresiones quote tres modos, conversión E31 y rechazo de snapshots anteriores sin reescribirlos. |
| F04 | Fracciones BigInt para productos/descuentos/redondeo HALF_UP; reparto proporcional exacto también en API, con desempate por índice. Editor de porcentajes y unitarios usa la misma regla. | `product_decimal_money_test.dart`, widget `.29−50%=.15`, prueba de empate API y 1884 vectores app/API idénticos. |
| F05 | Tasa heredada separada de cero explícito, marker compatible en mapas y columna SQLite v9 nullable; PDF y pantalla usan tasa efectiva. | `tax_rate_inheritance_test.dart`, migración sintética v8→v9 y fiscalidad de producto en pantalla. |
| F06 | Huella financiera capturada al abrir pago y validada tras diálogo/autorización antes de enviar. Cambio de importe exige revisar y confirmar de nuevo. | `checkout_financial_snapshot_test.dart`: cambio18%→16% impide confirmar el importe obsoleto y conserva ticket. |
| F07 | Costos unitarios nuevos normalizados a centavos antes de multiplicar; costo por partida redondeado antes de sumar, utilidad desde esos mismos valores. Modelos/offline aplican la misma regla. | PG costo1.155→1.16×2=2.32; partidas fraccionarias0.12+0.12=0.24; snapshot histórico explícito preservado. |
| F08 | Utilidad de cotización calculada sin ITBIS, igual que la venta. | PG compara quote/venta y sumas por partida. |
| F09 | Lista o cliente de cabecera recalcula precios aplicables y metadata; respeta precios manuales con permisos actuales. | 17 regresiones quote, incluidas listas automática/manual, precio70 y volver a predeterminada. |
| F10 | Subtotal comercial restaurado deriva de unitario×cantidad, sin sumar otra vez el impuesto del snapshot de total. | Widget restaurado muestra subtotal100, impuesto18 y total118. |
| F11 | Grants de distintos scopes coexistentes sólo en memoria, bundle bounded y cada JWT verificado; consumo por petición/identidad del grant. | Pruebas guard/price-lists y `admin_authorization_transport_test.dart`, incluidos PIN renovado y respuesta antigua. |
| F12 | Replay sin PIN nuevo sólo llega al servicio con tenant, actor y clientRequestId propios ya confirmados; no recibe autoridad de escritura. | Guard rechaza otras identidades y nuevos registros; servicio valida contenido antes de devolver la venta. |
| F13 | Otra identidad para una cotización facturada devuelve conflicto tipado con referencia a la venta existente; no se presenta como éxito de otra petición. | PG replay exacto retorna original, ID nuevo recibe `SOURCE_QUOTATION_ALREADY_INVOICED`; clasificación cliente sin falsa incertidumbre. |
| F14 | Replay verifica origen, descuento general y datos de pago explícitos además de partidas y total. | PG rechaza cambiar descuento0→20 o efectivo118→200, conserva una sola venta. |

No se añadió una migración PostgreSQL ni se hizo reparación de datos históricos.
La exclusividad se ejecuta mediante bloqueo transaccional de la cotización
tenant-scoped; no se alteró la política existente de ventas eliminadas.

## Comprobaciones finales

- `npm run api:build`: PASS, Prisma generado sólo en dependencias del worktree.
- `npm --workspace apps/api test -- --silent`: 3402 PASS, 699 omitidas por sus
  gates/entornos; log `.uat/deep-fix-all-api-tests.log`. Después del ajuste final
  de precisión de costos se repiten pruebas financieras específicas y PostgreSQL.
- Regresión de ventas/cotizaciones/impuestos/listas/auth: 344 PASS;
  `.uat/deep-fix-backend-regressions.log`.
- `python .uat/run_discount_regression.py`: suites atómica, adaptador fiscal,
  cotizaciones financieras y allowlist sobre PostgreSQL16 tmpfs, puerto56712;
  127 PASS, resultado final en `.uat/postgres-regression/ecf-postgres-regressions.log`.
- Flutter: 493 PASS en cotizaciones, impuestos, documentos, listas, durabilidad,
  clasificación de fallos y autenticación; `.uat/deep-fix-full-flutter.log`.
  Tras el último ajuste de costo unitario: 72 PASS financieros específicos,
  `.uat/deep-fix-final-financial-tests.log`.
- `flutter analyze --no-pub <19 archivos fuente/pruebas>` y análisis posterior de
  siete archivos monetarios: PASS sin observaciones. Logs
  `.uat/deep-fix-final-analyze.log` y `.uat/deep-fix-final-money-analyze.log`.
- 1884 vectores sintéticos comparados con API compilada: cero discrepancias;
  `.uat/deep-fix-vectors.log`.
- `git diff --check`: PASS.

La suite PostgreSQL no invoca proveedores. La base temporal usa etiqueta de
propietario, loopback, nombre exacto y tmpfs verificados por el harness.

## Incidencias de validación resueltas

Las primeras consultas del bloqueo usaron nombres de tabla/columna equivocados;
se corrigieron contra el schema Prisma antes de obtener las regresiones verdes.
Una prueba antigua aceptaba como replay la conversión con un ID nuevo; se
actualizó al contrato explícito y se agregó el caso de conflicto con referencia.
Se corrigieron fixtures antiguas para representar tasas heredadas como ausentes.
Un ensayo de generación Prisma coincidió con Jest usando la DLL de Windows y
falló EPERM; se repitió secuencialmente al terminar el proceso. Ninguno de esos
ensayos fallidos se presenta como prueba aprobada.

## Límites del GO

Las protecciones cubiertas por las pruebas están verificadas localmente. Esto
no garantiza ausencia de cualquier error futuro ni acredita emisión externa o
impresión física. Publicación/instalación, prueba con proveedor/DGII y aceptación
de impresora quedan pendientes. No se enviaron intentos antiguos, no se modificó
producción y no se generó un release oficial en esta intervención.
