# Integración de trabajos FullPOS — 13/12/2026

## Origen y conservación

Rama `integration/fullpos-cierre-20261213`, creada desde el remoto actualizado
`origin/production-main` (`1a1f2d4e2`, merge del PR74). Se revisó el commit de
recibos `7a54a4f01` y se consolidaron los141 archivos locales de la rama
`agent/fiscal-wire-20261212` en `2cffcfc32`. La integración sin conflictos está
en `94126a8c9`. Antes de añadir este informe y el archivo histórico, el árbol
integrado era idéntico al candidato funcional comprobado.

Inventario de las28 worktrees registradas y de la copia original del repositorio.
Comparación de cambios locales contra su HEAD, contra el contenido integrado y
por fusión de tres vías, sin modificar ni limpiar otras worktrees. Evidencia
local: `.uat/all-worktrees-20261213.json` y
`.uat/pending-work-classification.json` en la worktree fiscal original.

## Trabajos incluidos

- Recuperación automática de ventas confirmadas, comprobación por lotes y botón
  único para pendientes; protección de respuesta atrasada, cuenta y empresa.
- Cierre técnico seguro de identidades sin registro, condicionado a configuración
  y cliente compatible; evidencia conservada y exclusión de envíos atrasados.
- Continuidad de cobro del mismo ticket después del cierre, identificación nueva,
  protección de duplicados y ventas independientes permitidas.
- Reconciliación de apertura/cierre de caja y recuperación de turnos ya registrados.
- Consistencia fiscal de cantidades, descuentos y redondeo por tipo impositivo;
  importes originales congelados, cotizaciones concurrentes y devoluciones parciales.
- Precios manuales/PIN, aislamiento y clasificación Producto/Servicio.
- Recibo térmico fiscal legible, sin ITBIS ni unidad en cada artículo y sin
  leyenda de unidad debajo de la tabla; PDF conserva su representación propia.
- Evidencia de los hallazgos anteriores y sus correcciones; los NO-GO históricos
  no sustituyen el estado de los informes finales ni acreditan un deploy.

## Comparación con otros chats

| Fuente local | Tratamiento |
| --- | --- |
| `fp-ecf-auth-pricing-20261212`, `fp-ecf-discounts-20261212`, `fp-ecf-pin-20261212`, `fp-ecf-regression-20261212`, `fp-ticket-empty-hotfix-20261211` | Cambios base incorporados o evolucionados por las correcciones fiscales posteriores. Se conserva la versión final probada; no se restaura código anterior sobre ella. |
| `fp-plan-guard-20261203` | Protecciones, excepciones, cupos y versiones reportadas ya incorporados en la línea integrada. Los tres solapamientos de ventas/cotizaciones corresponden a código fiscal y mocks evolucionados; se conservan las comprobaciones de derechos vigentes. |
| Ramas de updater, tickets, recuperación, PR71 y PR72 | Historial anterior incorporado o sustituido por la integración publicada y por PR74. Una diferencia de SHA no implica trabajo perdido: se comparó también contenido. |
| Versiones Windows153/155 y candidatas históricas | No se restaura su pubspec ni se baja la versión actual `1.0.11+156`. Una nueva publicación necesita su versión/artefacto propios después del merge. |
| Copia original en `C:/Users/pc/DEV/PROYECTOS/PRODUCTOS/DaleVentas POS` | Mejoras de limpieza tolerante del updater, búsqueda móvil, productos y clientes presentes o evolucionadas. Se preservan sin modificar sus archivos originales; el test textual antiguo de búsqueda no sustituye los tests actuales y usa una etiqueta sin el acento corregido. |
| Registrantes de plugins, capturas, prototipo HTML y reportes generados | No se incorporan como cambios funcionales; permanecen intactos en sus ubicaciones. No se publican capturas de cuentas reales como evidencia de CI. |

### Instalador antiguo encontrado

Se preserva en `archives/WINDOWS_RUNTIME_LEGACY_20261213.json` la implementación
no publicada de aprovisionamiento VC++, el cambio de Inno Setup, su README y el
harness de VM limpia encontrados en la copia original. Es un archivo histórico
**no ejecutado y no aplicado**. No aplicar el parche íntegro sobre el instalador
actual: fue creado contra un instalador antiguo y requiere revisión de identidad,
mutex, rutas y aceptación en VM limpia. No se anuncia ese trabajo como validado
ni se modifica el empaquetado actual para esconder la falta de dicha aceptación.
La copia fuente y las demás ramas permanecen disponibles; no se borró trabajo.

## Validación y publicación

Las comprobaciones del candidato se conservan en sus informes:115 pruebas
dirigidas de continuidad/recuperación y107 con PostgreSQL real reejecutadas en
13/12/2026; anteriormente565 Flutter/5 omitidas condicionadas, análisis sin
incidencias y compilación web local PASS. Se vuelven a ejecutar el conjunto
completo de backend y Flutter, compilación API, análisis, regresión PostgreSQL
y gates remotos sobre la rama integrada. Los resultados definitivos se adjuntan
al PR; este informe no presenta una comprobación en curso como aprobada.

En la worktree integrada ya terminaron: `npm run api:build` PASS;
`flutter analyze --no-pub` sin incidencias; conjunto backend completo no-e2e
3,474 PASS/747 omitidas condicionadas; cinco suites PostgreSQL reales con170
PASS (facturación, devoluciones, adaptación fiscal, cotizaciones y recuperación).
El conjunto completo Flutter y los gates remotos continúan al registrar esta
actualización; sus resultados finales se publicarán en la descripción del PR75.

No se han mezclado cambios de APPYRA CRM o APPYRA IA en el repositorio FullPOS.
Este inventario no afirma acceso a conversaciones no disponibles: usa código,
ramas, worktrees y documentos realmente encontrados en disco y GitHub.

## Orden de despliegue y límites

1. Terminar controles del PR, revisión y merge a `production-main`.
2. Renovar respaldo y revisar la migración aditiva
   `20261212170000_sale_initial_request_snapshot` (columna nullable, sin backfill).
   No se aplicó migración compartida o productiva en esta integración.
3. Construir imágenes desde el SHA fusionado fuera de producción; conservar
   digests previos, variables, credenciales y volúmenes.
4. Desplegar backend compatible y comprobar salud; después PWA y clientes
   instalados compatibles. El PR no publica por sí solo un instalador Windows.
5. Mantener apagado el cierre técnico automático hasta que todas las instancias
   backend tengan guardia/bloqueo y se complete el despliegue compatible. Su
   configuración productiva requiere autorización explícita independiente.
6. Aceptar los pendientes reales en modo de comprobación, sin repetir cobros.

Rollback: conservar la guardia de identidades cerradas cuando ya se haya usado
el cierre técnico. Desactivar el flag pausa nuevos cierres; no elimina evidencia.
No retirar la columna ni restaurar la base como rollback ordinario. Datos de caja,
ventas, dinero recibido, licencias y fiscalidad no se reparan por borrado masivo.

PR preparado no equivale a deploy autorizado/ejecutado. Ninguna operación
productiva se realizó durante la preparación de esta rama.
