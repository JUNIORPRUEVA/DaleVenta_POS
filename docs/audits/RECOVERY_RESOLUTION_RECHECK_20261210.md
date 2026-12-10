# Centro de recuperación — revisión adicional local

## Alcance y criterios

Encargo del propietario: comprobar Verificar, Eliminar pendiente y Hacer el
cobro de nuevo; evitar pendientes innecesarios y bloqueos; usar avisos naranja
suave. Se conserva la detención antes del PR. Worktree propio
`C:/t/fp-final-review-20261210`, base `ec7bbbadf`; sin cambios productivos.

Un rechazo confirmado permite corregir el ticket sin dejar un cobro incierto.
Un timeout o ausencia de registro no demuestra que no se recibió dinero:
conserva evidencia y exige la comprobación/decisión del encargado. No se eliminan
ventas, pagos, documentos fiscales ni numeraciones al cerrar un pendiente.

## Hallazgos y correcciones mínimas

- La autorización de otra venta se guardaba antes de registrar su auditoría.
  Se invirtió ese orden y se vuelve a comprobar la cuenta antes de otorgar el
  permiso. Un fallo de auditoría no debe habilitar una operación nueva.
- La nota de la declaración liberaba su `TextEditingController` tras una espera
  fija de 300 ms. La prueba de pantalla reprodujo uso después de dispose cuando
  la transición aún no había terminado. Se espera `DialogRoute.completed`,
  cuya garantía se verificó en el SDK instalado (`widgets/routes.dart:115–121`),
  y se conserva la liberación en finally. La prueba demora deliberadamente los
  frames de cierre para comprobar esa condición.
- La salida a Facturación evita intentar cerrar la ruta raíz. Se prueba tanto
  una ruta directa como el recorrido real con Recuperación abierta mediante
  `Navigator.push` encima de Facturación.
- Un cambio de sesión deja un mensaje explícito; una resolución no confirmada
  no afirma que se haya guardado la decisión. Los errores conservan el intento
  y los botones vuelven a estar disponibles.
- Los avisos de cobro, insignias de sincronización y el aviso de lectura del
  Centro usan los tokens `warning`, `warningSoft` y `warningBorder`. No se cambia
  la clasificación financiera de errores ni la política de reintentos.

## Recorridos comprobados

Las pruebas de botones usan widgets reales, navegación real, SQLite temporal y
respuestas HTTP simuladas. Cubren:

1. Verificar una venta confirmada retira el aviso y conserva la auditoría.
2. Eliminar pendiente cierra la revisión administrativa y libera el carrito.
3. Si la decisión recibe 503, el intento permanece; al reintentar con respuesta
   válida se resuelve sin atascar el botón.
4. Preparar otra venta conserva E31, RD$23,300, RNC y SERVICE en el traspaso al
   editor. No ejecuta un cobro desde Recuperación ni cierra el intento original.
5. El permiso es de un solo uso; si falla su auditoría, no queda disponible.
6. Si la venta aparece entre la consulta y la decisión, no se declara ausente
   ni se prepara otra venta. Se registra la confirmación encontrada.
7. Los ensayos existentes de `checkout_cash_recovery_test.dart` comprueban
   retirar el pendiente confirmado por el servidor, cobrar nuevamente el mismo
   ticket con una identidad nueva y conservar ambas evidencias tras reabrir DB.

Además, `.uat/ticket_checkout_probe.py` ejecutó HTTP real contra Nest y PostgreSQL
propios. Comprobó que una revisión NOT_FOUND se puede resolver como no realizada,
que repetir su publicación no la reabre y que una venta registrada impide esa
declaración con HTTP 409. Sigue comprobando el cobro único concurrente (201/409),
replay, cierre atómico y un solo descuento de stock. No hubo emisión externa.

## Evidencia y límites

- `C:/t/fp-recovery-final-green.log`: **742 PASS, 5 omitidas, cero fallos**,
  ejecución final completa de `test/core/offline`, `test/features/offline`,
  `test/modules/ventas` y `test/modules/cotizaciones`, con `--no-pub --concurrency=1`.
  Incluye los 15 casos de la pantalla y los reintentos del mismo ticket.
- `C:/t/fp-recovery-analyze-final.log`: `flutter analyze --no-pub` PASS sin
  incidencias. El primer análisis señaló un import redundante de una prueba;
  se retiró y se repitió el análisis (6.3 s).
- `C:/t/fp-recovery-windows-final.log` y `.uat/local-windows-evidence.log`:
  compilación nativa Windows UAT PASS y **2 pruebas PASS** (5 s tras iniciar).
  La primera ejecución (`C:/t/fp-recovery-windows-run.log`) se interrumpió porque
  el ensayo esperaba sin límite el `.future` de un proveedor autoDispose.
  Se inspeccionó únicamente la ventana del ejecutable UAT con Computer Use:
  estaba minimizada; al restaurarla mostraba un pendiente y el backend local
  respondía 200 a salud. No se actuó sobre la otra ventana de FullPOS instalada.
  El fixture mantiene ahora una suscripción, observa la generación actual con
  espera acotada y exige AsyncData sin errores; no simula el resultado HTTP ni
  omite la comprobación de obligaciones vacías. Se añadieron límites de conexión
  y recepción únicamente al cliente Dio del ensayo.
  Evidencia nativa final en
  `C:/Users/pc/AppData/Local/Temp/fullpos-sales-evidence-20261210-o47fivk6/`;
  se inspeccionó `03-centro-recuperacion.png`. La reapertura es de SQLite, no
  un reinicio de Windows.
- `C:/t/fp-recovery-buttons-after.log`: primer grupo de 12 pruebas de pantalla
  aprobado, antes de ampliar los casos de navegación/confirmación concurrente.
- `C:/t/fp-recovery-expanded.log`: la primera ampliación detectó dos fixtures
  que iniciaban SQLite fuera de la zona asíncrona real al abrir la ruta; se
  corrigió solo la inicialización del ensayo, conservando sus aserciones.
- `C:/t/fp-recovery-final-regression.log`: 729 PASS, 5 omitidas, 13 FAIL al activar
  capturas en toda la batería. Los fallos son temporizadores de los fixtures de
  Facturación pendientes al terminar. Se aisló el manual IA con `_EmptyManual`
  en todos los fixtures de esa pantalla, no solo en los de tickets remotos.
  No se presenta esa ejecución como verde.
- `C:/t/fp-recovery-final-regression-standard.log`: 741 PASS, 5 omitidas, 1 FAIL
  en la nueva simulación de cierre lento: el ensayo pulsaba antes de reconstruir
  el botón habilitado por el texto. Se conserva la aserción y se comprueba que
  el botón esté habilitado antes del toque. `C:/t/fp-recovery-slow-dialog-final.log`:
  1 PASS, incluido el retraso de frames y la resolución SQLite.
- `C:/t/fp-recovery-validated-regression.log`: 741 PASS, 5 omitidas, 1 FAIL en la
  aserción nueva de salida por ruta directa, que observaba ambas páginas durante
  la transición. Se espera el final de la transición antes de exigir que no
  quede la pantalla anterior; no se elimina ni relaja esa aserción.
- Captura inspeccionada del POS real renderizado por el widget test:
  `.uat/evidence/recovery-warning/checkout-warning-android.png` (1280×900,
  aviso naranja; el sufijo es la plataforma del renderer, no un equipo Android).
- Captura inspeccionada del widget del Centro a 390 px:
  `.uat/evidence/recovery-ui/recovery-390.png`.
- `.uat/ticket-checkout-result.json`: resultados agregados del probe HTTP real
  local, sin credenciales. Los lanzadores `.uat` son locales e ignorados.

Las capturas no son una operación en la cuenta real de FULLTECH. Este trabajo
no modifica el pendiente histórico de FULLTECH ni el caso LANOTABAR RD$2033.
No asegura aceptación DGII de una factura que no se haya emitido. La versión
instalada antigua sigue sin recibir estas correcciones hasta una publicación
posterior autorizada, con migración y actualización de clientes coordinadas.

## Checkpoint anterior: NO-GO (superado en la reanudación indicada abajo)

La funcionalidad de resolución y las pruebas nativas pasaron. El modo adicional
de exportar todas las capturas de Facturación sigue sin quedar verde. No se
presenta el trabajo completo como cerrado ni se habilita publicación.

Comando fallido (desde `apps/fulltech_app`, con
`FULLPOS_MOBILE_VISUAL_QA` apuntando al directorio local de evidencias):

```text
flutter test --no-pub test/modules/cotizaciones/billing_ecf_selector_visible_test.dart --concurrency=1
```

Resultado de los tres intentos de corrección del modo de capturas:

| Intento | Log | Resultado |
| --- | --- | --- |
| Aislar el manual IA | `C:/t/fp-recovery-visual-final.log` | 13 PASS, 8 FAIL |
| Avanzar frames tras exportar la imagen | `C:/t/fp-recovery-visual-complete.log` | 15 PASS, 6 FAIL |
| Drenar cancelaciones tras disponer los propietarios | `C:/t/fp-recovery-visual-cleanup.log` | 13 PASS, 8 FAIL |

Error observado: `A Timer is still pending even after the widget tree was
disposed.` La traza incluye `_savePhonePreview` → callback de restauración del
editor → `_applyProductCategoryFilter` → `ProductSearchController` →
`DioMixin.fetch`. Es un fallo del ensayo con exportación activada; la misma
batería estándar pasó dentro de las 742 pruebas. No se ha demostrado que sea un
bloqueo del cobro productivo. La causa final de esos temporizadores sigue
pendiente de aislar; no se añade otra corrección especulativa al producto.

Se retiraron los dos ensayos de limpieza que no cerraron el fallo (frames extra
y reordenar el teardown), conservando el aislamiento del manual y todas las
aserciones. Las capturas verificadas, incluida la nueva advertencia naranja,
quedan guardadas. Los tests nativos y su consulta HTTP real siguen en verde.

Se aplica AGENTS.md §13: “Limit: **3** correction attempts on the same failure;
then stop and report NO-GO with evidence and the exact failure.” No se desactiva
ningún test ni se elimina una aserción para cambiar ese resultado.

Pendiente para retomar: aislar el trabajo asíncrono de catálogo iniciado durante
la exportación, cerrar los ocho ensayos afectados, repetir el análisis sobre el
checkpoint final y ejecutar la compilación web local. Esos dos últimos comandos
no se ejecutaron en el lanzador final porque la prueba previa terminó con error.
El análisis anterior de la app y la compilación nativa sí se ejecutaron y sus
resultados están registrados arriba. No hubo push, PR, merge ni deploy.

## Reanudación solicitada por el propietario — 10/12/2026

Plan local: aislar el origen del fallo de capturas sin cambiar código de
negocio, mantener todas las aserciones, repetir la batería afectada y cerrar
análisis/compilación web pendientes. Producción y PR permanecen intactos.

Evidencia de causa:

- Instrumentar el ciclo completo de Dio y drenarlo en teardown no resolvió el
  fallo (13 PASS, 8 FAIL; `C:/t/fp-recovery-visual-tracked.log`). La instrumentación
  se retiró. El SDK verifica los temporizadores antes del teardown de package:test.
- El caso de turno vencido, ejecutado solo con capturas, pasó sus tres variantes
  (`C:/t/fp-recovery-visual-isolated.log`). El fallo dependía del orden.
- La prueba anterior de cierre remoto sustituía la fábrica global de SQLite por
  FFI y no la restauraba. Las capturas posteriores permitían que callbacks de
  caché arrancaran E/S real bajo el reloj simulado del widget test.
- Se conserva/restaura `databaseFactoryOrNull`, incluida la ausencia original
  de fábrica. Un primer ensayo usó el getter no nullable y falló con
  `databaseFactory not initialized` (20 PASS, 1 FAIL;
  `C:/t/fp-recovery-visual-factory.log`); se corrigió usando la API nullable
  exportada por la dependencia instalada. No se cambió SQLite en el producto.
- Resultado completo con exportación activa: **21 PASS, cero fallos**
  (`C:/t/fp-recovery-visual-final-closed.log`). Ninguna aserción desactivada.

Se volvió a inspeccionar la captura real del widget de Facturación a 1280×900:
`.uat/evidence/recovery-warning-final/checkout-warning-android.png`. El aviso de
prevalidación es naranja suave y el carrito sigue visible y editable. No es una
venta productiva ni una captura de un dispositivo Android.

Validación repetida sobre la corrección final, desde `apps/fulltech_app`:

```text
flutter test --no-pub test/core/offline test/features/offline test/modules/ventas test/modules/cotizaciones --concurrency=1
742 PASS, 5 omitidas, 0 FAIL (2 min 58 s).
Log: C:/t/fp-recovery-closure-regression.log

flutter analyze --no-pub
No issues found (91.6 s).
Log: C:/t/fp-recovery-closure-analyze.log
```

Las omisiones de esta batería son opt-in (ensayos de API local, copia SQLite y
proceso externo); no se presentan como ejecutadas por ese comando. Los ensayos
HTTP/PostgreSQL y Windows ejecutados por separado figuran en las evidencias
anteriores. No cambió el código de aplicación desde esas pruebas nativas.

Límites de publicación conservados: no hay actualización del PR, push ni merge.
La migración aditiva del cobro único sigue siendo exclusivamente local; su
aplicación productiva requiere preparación, respaldo y autorización separados.
El despliegue debe coordinar API y clientes que envían la identidad del ticket:
las versiones antiguas no ofrecen la garantía de cobro único entre equipos.
El pendiente histórico de FULLTECH y el caso LANOTABAR no se borraron ni se
declararon resueltos en producción. Tampoco se emitió un e-CF real.

## Cierre local final: GO para revisión; producción permanece NO-GO

```text
flutter build web --no-pub --release --dart-define=FULLPOS_UAT_PROFILE=true --dart-define=APP_ENV=local --dart-define=API_BASE_URL=http://127.0.0.1:46554
PASS: Built build/web (93.6 s), destino de API exclusivamente local.
Log: C:/t/fp-recovery-closure-web.log

git diff --check
PASS (sin errores de whitespace).
```

El compilador advierte incompatibilidades de dependencias para un posible
build WebAssembly (`flutter_secure_storage_web`, `geolocator_web`, `image`,
`socket_io_common`). Este comando generó correctamente la versión JavaScript;
no se solicitó ni se declara validada una versión Wasm.

La única modificación de código en esta reanudación son cuatro líneas en el
fixture de SQLite del test de Facturación. Se revisó el diff final y no quedaron
la instrumentación de Dio ni esperas especulativas nuevas. Se mantienen las
correcciones de recuperación/cobro de los checkpoints anteriores y todas sus
aserciones. No se ofrece una garantía absoluta fuera de los escenarios probados.

Próxima fase, fuera de este encargo: revisar e integrar los checkpoints en el
candidato limpio, comprobar CI de ese candidato y preparar el plan coordinado
de migración/API/clientes. Se conserva la instrucción de detenerse antes del PR.
