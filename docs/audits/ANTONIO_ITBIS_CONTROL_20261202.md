# ITBIS independiente visible — corrección de soporte Windows

## Hallazgo y alcance

Lectura acotada de la empresa Antonio Celulares: e-CF desactivado, impuestos
activados al 18 %, precios con ITBIS incluido, certificación no iniciada y cero
documentos electrónicos. No se modificaron sus datos ni su configuración.
El backend activa impuestos al habilitar e-CF y conserva su estado al apagarlo.
Ese comportamiento estaba documentado y probado; la UI ocultaba las opciones
de impuestos al apagar e-CF, dejando sin una salida clara al cliente.

## Corrección mínima compatible con la API desplegada

Empresa expone «Utilizar ITBIS» cuando e-CF está apagado. Se guarda usando el
PATCH /settings existente, sin campos nuevos ni cambios de backend/Prisma.
Si ITBIS sigue activo se muestra el modo de precios también con e-CF apagado.
La confirmación de apagado e-CF explica que ITBIS se conserva y cómo apagarlo.
No se ejecutan dos escrituras compuestas ni se promete una transacción conjunta
entre los dos switches: cada acción conserva su operación existente.

La tasa, modalidad de precios y productos se conservan. Los históricos no se
recalculan. Con e-CF activo, el control independiente no se presenta: activar
e-CF sigue habilitando impuestos como antes. No se desactivan impuestos de otras
empresas ni se deduce una intención fiscal a partir de un cambio de pantalla.

Esta solución elimina el estado oculto y ofrece recuperación explícita para
las empresas que ya quedaron con e-CF apagado e ITBIS activo. No implementa el
apagado automático/atómico de ambos módulos propuesto inicialmente: eso exige
un contrato nuevo y otro despliegue del backend. Se eligió la corrección mínima
compatible para la entrega urgente solicitada, explicándolo al propietario.

## Validación

- Flutter: 104 pruebas PASS de Empresa, interruptor e-CF, repositorio de settings,
  cálculo, caché multiempresa y sincronización fiscal de Facturación.
- Se prueba guardar ITBIS tanto false como true con e-CF apagado, lectura posterior
  y conservación de tasa/modo de precios.
- Se prueba que taxEnabled=false prevalece sobre tasa y modo guardados en productos.
- Backend: 3 suites, 52 pruebas PASS (settings, cálculo e independencia por empresa).
  Son pruebas automatizadas locales; no son ventas productivas ni una nueva base
  PostgreSQL de aceptación. No cambió código del backend.
- Capturas de pantalla real de widgets, datos ficticios, 390/834/1264 px:
  3 escenarios PASS. Se inspeccionaron visualmente escritorio y móvil.
- Primera pasada de UI: dos casos nuevos fallaron por temporizadores de caja al
  navegar al menú general. Se corrigió el fixture para comprobar guardado y lectura
  sin activar módulos ajenos. La repetición de las seis suites pasó completa.

Evidencias locales fuera de Git:

```
C:/t/taxfix-tests.log (primera pasada con dos fallos del fixture)
C:/t/taxfix-tests-final.log (104 PASS)
C:/t/taxfix-backend-regression.log (52 PASS)
C:/t/taxfix-visual.log (3 PASS)
C:/t/taxfix-visual/
C:/t/taxfix-analyze.log
```

## Entrega dirigida y uso

Windows 1.0.9 build 154, posterior al 153 publicado. Candidato de soporte para
entregar únicamente a Antonio; no crear AppRelease ni anunciarlo en el canal
estable, no desplegar PWA/backend y no modificar empresas productivas.
El instalador conserva AppId/rutas estables y usa el backend real autorizado.

Tras instalar, el administrador de Antonio debe abrir Empresa, mantener e-CF
apagado, desactivar «Utilizar ITBIS» y pulsar «Guardar empresa» con conexión.
Debe esperar confirmación del servidor y comprobar una venta nueva antes de
cobrar. Si aparece un guardado pendiente de sincronización, no asumir que el
servidor recibió el cambio. No emitir una factura electrónica de prueba.
Las facturas antiguas conservan su ITBIS y sus importes históricos.

La entrega del archivo no equivale a haber instalado o corregido ya el negocio.
Se debe comprobar luego el estado confirmado taxEnabled=false de Antonio, en
lectura y con su identidad acotada. Una posterior integración general requiere
PR/revisión y publicación propios; el trabajo queda conservado en rama separada.

## Cierre del candidato y preparación de integración

- `flutter analyze --no-pub`: PASS, sin incidencias (127,9 s).
- Script oficial `scripts/build/build_windows_release.ps1`: PASS; Windows release
  compilado en 393,4 s y empaquetado con Inno Setup.
- Instalador 1.0.9 (154): 43.037.796 bytes; SHA256
  `80d50565123e3c389e5a44230ed9dd880ea33243dc5a7b615978c3d36219cf89`.
- Verificador nativo con el instalador real: 4 PASS. Acepta el build correcto
  con la excepción local explícita y rechaza hash/build incorrectos y un
  instalador sin firma cuando no se permite la excepción. No lanzó el setup.
- Actualización instalada 153 → 154 en variante per-user aislada: PASS;
  152 archivos de programa idénticos al payload y seis archivos sintéticos
  intactos. SQLite conserva integridad y contenido. Se desinstaló la variante
  QA al finalizar. No es una instalación en el equipo real de Antonio.
- Artefacto sin firma digital; no se publicó un AppRelease del build 154.
  El canal público seguía anunciando el build 153 al verificar la entrega.
- Evidencias adicionales: `C:/t/taxfix-windows-build.log`,
  `C:/t/taxfix-native-real.log`, `C:/t/fp154-install-qa/result.json` y
  `C:/t/fp-taxfix/installer/output/release-metadata.json`.

El propietario solicitó después preservar e integrar la corrección mediante
PR hacia production-main. El PR incluye código, pruebas, versión 154 y este
informe; no incluye el EXE, credenciales, cachés, bases locales ni capturas.
Los controles de GitHub sobre el PR son el siguiente gate. Merge no implica
despliegue ni publicación del instalador a todos los negocios.
