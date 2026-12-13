# Corrección de descuentos y cantidades — 12/12/2026

## Alcance autorizado y aislamiento

El propietario autoriza corregir los siete hallazgos de la auditoría ampliada.
Ejecución continua controlada: auditoría, plan, implementación y validación local;
no incluye commit, push, release, despliegue, emisión ni cambios productivos.
Writer exclusivo: `agent/ecf-descuentos-cantidad-20261212`, worktree
`C:/t/fp-ecf-discounts-20261212`, base `7a54a4f01`.
Los veinte archivos modificados anteriores y dos informes se copiaron sin alterar
el worktree original. Su contenido previo está preservado en
`.uat/preexisting-baseline/` para distinguir esta corrección del trabajo heredado.

## Plan y criterios de aceptación

1. Total autoritativo único desde el cálculo fiscal, incluso sin ITBIS. El total
   esperado del cliente comprueba coherencia; no corrige precios silenciosamente.
2. ITBIS adicional agregado por tasa, con reparto determinista de centavos por
   partida. Mantener la conciliación estricta y los importes históricos.
3. Conservar precio final manual al cambiar cantidades/lista y ante respuestas
   asíncronas. Diferenciarlo explícitamente de una rebaja automática de lista.
   Validar el permiso existente `applyDiscounts` (ADMIN, grant efectivo o PIN con
   ese scope). No equiparar permiso mayorista con permiso de descuento.
4. Invalidar snapshots derivados al editar cantidad/precio/costo, manteniendo
   inalterada la lectura de snapshots históricos. Guardar el indicador manual
   en tickets/cola/DTO y cotización local mediante columna SQLite aditiva con
   default falso. Ninguna migración PostgreSQL ni reescritura histórica.
5. Precios comerciales nuevos coherentes con persistencia de dos decimales:
   cuantizar en edición antes de multiplicar; rechazar precios API no
   representables antes de registrar una venta. No alterar solicitudes ya
   confirmadas ni ampliar tolerancias. El precio fiscal derivado de impuesto
   incluido conserva su precisión contractual independiente.
6. Cantidades e-CF: verificar dos decimales antes del intento y en backend. No
   redondear cantidades ni relajar el esquema. Venta normal conserva la precisión
   admitida por la unidad. Referencia DGII consultada: Formato e-CF V1.0, campo
   CantidadItem: 16 enteros y 2 decimales.
7. Precio original de nuevas líneas no inferior al precio final. Evitar bruto
   menor que el cobrado o descuentos negativos.

## Validación prevista

Pruebas permanentes de importes, permisos, persistencia local/cola, edición
asíncrona, rechazos definitivos y recuperación ambigua; integración PostgreSQL
exclusivamente local con datos ficticios y proveedores externos deshabilitados;
build API, análisis y regresión Flutter de ventas, cotizaciones, offline y fiscal.
Validación funcional/visual de la pantalla mediante fixtures locales, sin tocar
la cuenta del negocio. Las omisiones y fallos se registrarán con su alcance.

## Fuentes y decisiones

El precio comercial se persiste como Decimal(12,2); no se propone aumentar esa
escala. El porcentaje se aplica sobre el unitario y se redondea a centavos antes
de multiplicar cantidades, mostrando el mismo precio que se envía y conserva.
Una API antigua que envíe cuatro decimales sin representación comercial exacta
recibirá un rechazo tipado, no un importe cambiado silenciosamente.

DGII: https://dgii.gov.do/cicloContribuyente/facturacion/comprobantesFiscalesElectronicosE-CF/Documentacin%20sobre%20eCF/Formatos%20XML/Formato%20Comprobante%20Fiscal%20Electr%C3%B3nico%20%28e-CF%29%20v1.0.pdf

## Resultado implementado

1. Venta normal y fiscal toman el total del mismo calculador. El total esperado
   sólo valida: `SALE_TOTAL_MISMATCH` rechaza sin modificar unitarios ni cobrar.
2. ITBIS adicional agrupado por tasa y distribución estable de centavos; Flutter
   replica la regla incluida/adicional. No se amplió ninguna tolerancia fiscal.
3. `manualUnitPriceOverride` distingue descuento explícito de precio automático.
   Se mantiene al cambiar cantidades y descarta respuestas antiguas. Las
   cotizaciones nuevas y editadas resuelven precios en el servidor.
4. El guard exige ADMIN, grant efectivo o PIN `applyDiscounts`, adicional a los
   permisos ordinarios. No se reutiliza `adminAuthorized` genérico. El PIN se
   conserva en memoria hasta el POST/PATCH apropiado; los GET no lo consumen.
   No se guarda en tickets, SQLite ni cola. Un precio que depende sólo de PIN
   necesita conexión; un POST ambiguo conserva el intento para recuperación.
5. Editar cantidad/precio/costo invalida sólo los snapshots derivados afectados.
   Los históricos siguen leyendo sus importes congelados. El flag viaja por
   tickets, recuperación, payload/replay y SQLite v8 (columna aditiva).
6. La edición cuantiza el unitario comercial a centavos antes de multiplicar.
   API rechaza nuevos unitarios incompatibles con la escala persistida mediante
   `SALE_UNIT_PRICE_PRECISION_UNSUPPORTED`. Las cantidades e-CF de tres decimales
   se detienen antes del intento local y antes de la transacción del servidor
   con `ECF_QUANTITY_PRECISION_UNSUPPORTED`. Las ventas normales mantienen las
   cantidades autorizadas por su unidad.
7. Subir precio corrige la referencia original y el bruto; salir de una lista
   más cara no crea descuentos ficticios. Incluye la entrada manual rápida.

## Archivos propios principales

- API: `auth/roles.decorator.ts`, `roles.guard.ts`, controladores/DTO de ventas
  y cotizaciones, `sales.service.ts`, `cotizaciones.service.ts`,
  `price-lists.service.ts`, `tax-calculation.service.ts`, allowlist local e-CF.
- Flutter: `cotizaciones_screen.dart`, `cotizacion_models.dart`,
  `sales_models.dart`, `ventas_repository.dart`,
  `cotizaciones_local_repository.dart`, `product_tax_preview_calculator.dart`,
  tres archivos de autorización administrativa y sus pruebas.
- Regresiones: suites de impuestos, permisos, precio manual, PostgreSQL atómico,
  edición asíncrona, durabilidad del cobro, modelos y migración SQLite sintética.

El diff también conserva veinte modificaciones previas, incluidas impresión y
adaptador fiscal. No se atribuyen a esta intervención ni se alteró su worktree
de origen. No se añadieron dependencias ni migraciones PostgreSQL.

## Validaciones ejecutadas

- `npm ci --ignore-scripts --no-audit --no-fund`: PASS, dependencias propias.
- `npm run api:build`: PASS antes y después de integrar los servicios; última
  revalidación tras integración de cotizaciones registrada en `.uat/final-api-build.log`.
- `npm --workspace apps/api test -- --testPathPatterns='src/(sales|cotizaciones|tax|price-lists|auth)'`:
  319 PASS; 72 casos de integración omitidos sin la bandera PostgreSQL.
- `npm --workspace apps/api test -- --testPathPatterns='src/ecf'`:
  1644 PASS; 425 casos omitidos por sus gates/entornos de integración externos.
- `python .uat/run_discount_regression.py`: tres suites PostgreSQL 16 reales;
  100 PASS. Verifica importes, rollback, stock/caja/numeración, rechazo temprano,
  replay y cotización mayorista create/update. Proveedor externo deshabilitado.
- Flutter: `flutter test --no-pub --dart-define=API_BASE_URL=http://127.0.0.1:49999 ... --concurrency=1`:
  56 PASS en edición/cobro/venta rápida/clasificación manual y 102 PASS en
  impuestos/modelos/SQLite/snapshots/documentos/autorización. Logs:
  `.uat/flutter-final-checkout.log`, `.uat/flutter-models-regressions.log`.
- `flutter analyze --no-pub <15 archivos fuente y pruebas modificados>`:
  PASS, sin observaciones. `.uat/flutter-final-analyze.log`.
- `git diff --check`: PASS.

Las pruebas usan HTTP simulado o loopback, SQLite sintético y PostgreSQL tmpfs
`fullpos-ecf-discounts-20261212`, sólo 127.0.0.1:56712, con etiqueta de propietario
y base exacta verificadas. No copian `.env` real ni imprimen credenciales.

## Incidencias corregidas durante validación

El primer conjunto Flutter encontró una nulabilidad de `role`, corregida antes
del análisis final. Una carpeta Windows fija anulaba el aislamiento por test y
mezclaba fixtures: el conjunto de cobro se repitió usando sus carpetas temporales
individuales y pasó completo. El build de la actualización de cotizaciones
requirió declarar el snapshot JSON con su tipo Prisma; se revalidó el conjunto.
Los fallos iniciales no se contabilizan como aprobados.

## Límites y pendientes

Este resultado es GO para las correcciones locales verificadas, no una
certificación de toda la facturación ni una publicación. No se ejecutaron
commit/push, APK/instalador oficial, despliegue, emisión contra proveedor/DGII,
impresión física, migración de datos reales o reparación de intentos antiguos.
El caso pendiente anterior de RD$22,000 no se reenvió ni se eliminó.

Pendiente detectado al cerrar la primera intervención (resuelto en la
continuación descrita debajo): se conservaba la semántica heredada del calculador Flutter para `NO_TAX`; existen
modelos que lo usan como valor predeterminado de herencia y no se hizo una
migración de ese contrato en esta tarea. Antes de declarar cobertura fiscal
completa debe auditarse por separado el producto configurado explícitamente sin
impuesto frente al producto que hereda la configuración general.

## Continuación autorizada: modo sin impuestos

Plan local: reproducir la diferencia entre `NO_TAX` explícito y modo ausente;
respetar `NO_TAX` en el calculador; representar la herencia como cadena vacía en
el modelo de cotización (se omite del DTO), sin inventar un enum fiscal nuevo.
Conservar valores y snapshots históricos guardados, sin backfill. Ajustar
creación/sincronización del producto y fallback PDF; probar persistencia SQLite,
carrito, documentos y cálculo autoritativo sobre PostgreSQL temporal.
Sin release, emisión real, despliegue ni cambios en datos del negocio.

Implementación: calculador respeta el modo explícito; modelo de cotización,
construcción/sincronización del producto y almacenamiento local mantienen la
ausencia sin introducir otro enum de API. PDF sólo hereda ante modo ausente y
etiqueta correctamente el resultado calculado. Los valores fiscales históricos
con snapshots no se recalculan. La columna SQLite existente admite la cadena
vacía; no se cambió esquema ni se reescribieron filas previas.

Evidencia inicial: `NO_TAX` sobre RD$1,000 con impuestos empresariales activos
mostraba RD$152.54 de impuesto incluido; prueba roja reproducida en
`.uat/no-tax-before.log`. La prueba pasa después de la corrección tanto con
precios incluidos como adicionales.

Validación adicional: pruebas de modelo/DTO y SQLite distinguen ausencia y modo
explícito; sincronización permite pasar de herencia a exención y volver; PDF
preserva históricos y etiqueta nuevas líneas sin impuesto. PostgreSQL temporal
verifica venta electrónica y cotización con dos unidades, descuento general de
RD$10: explícito sin impuesto total190; herencia al18% total224.20. Replay no
duplica venta y no hay intentos de envío externo. Suite PostgreSQL: 102 PASS;
`.uat/postgres-regression/ecf-postgres-regressions.log`.

Regresión amplia descubrió un fixture de PDF anterior al redondeo agregado:
base1652.57 al18% debe producir impuesto297.46, no297.47. Se verificó con el
calculador autoritativo en Jest antes de actualizar exclusivamente esa fixture
sintética (total4153.46). No se modificaron documentos guardados. Suite fiscal
unitaria:29 PASS, `.uat/no-tax-api-tests.log`. Los dos fallos iniciales nuevos de
PostgreSQL correspondían a una aserción sobre un campo inexistente en SaleItem
y un teléfono obligatorio omitido en la fixture de cotización; corregidos sin
modificar servicios productivos.

Revalidación final de esta continuación:

```
flutter test --no-pub --dart-define=API_BASE_URL=http://127.0.0.1:49999
  test/modules/cotizaciones test/core/tax test/modules/documentos
  test/features/price_lists test/modules/ventas/sale_attempt_durability_test.dart
  --concurrency=1
PASS: 364 pruebas; .uat/no-tax-full-regressions.log.

flutter analyze --no-pub <12 archivos de esta continuación>
PASS: No issues found; .uat/no-tax-analyze.log.

npm --workspace apps/api test -- --runTestsByPath src/tax/tax-calculation.service.spec.ts
PASS: 29 pruebas; .uat/no-tax-api-tests.log.

python .uat/run_discount_regression.py
PASS: 102 pruebas PostgreSQL; proveedores externos sin invocar.

git diff --check
PASS.
```

GO local para el pendiente de herencia/NO_TAX. Permanecen pendientes publicación,
emisión real y aceptación física; esta tarea no los ejecuta ni los acredita.
