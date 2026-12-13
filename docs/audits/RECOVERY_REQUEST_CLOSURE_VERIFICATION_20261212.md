# Recuperación automática y cierre técnico — comprobación local

Fecha: 2026-12-12. Worktree propio `C:/t/fp-fiscal-wire-20261212`, rama
`agent/fiscal-wire-20261212`. Checkpoint inicial de 132 rutas en
`.uat/recovery-closure-baseline`; no se descartaron los cambios anteriores.

## Resultado funcional

La confirmación positiva anterior continúa funcionando. Se implementó el cierre
técnico de intentos ausentes después de tres horas desde su primer registro en
el servidor, con prueba durable y bloqueo de solicitudes originales atrasadas.
Es una capacidad local preparada y deshabilitada por defecto en producción.
No significa que un pago externo haya fallado ni autoriza repetirlo.

No existe una garantía de autocorrección de cualquier anomalía financiera.
Movimientos sin venta, importes/actores/turnos contradictorios, datos insuficientes
y revisiones escaladas conservan evidencia y requieren revisión. No se alteran
licencias, existencias, certificados ni declaraciones de dinero para ocultar un
problema. Sin conexión/autenticación válida, se espera y se reintenta según las
reglas existentes. Esta fase no limpia ni prueba los pendientes reales de Sarah
y Café ni de otra empresa productiva.

## Correcciones verificadas

1. **Cierre negativo y solicitud atrasada.** Creación de facturas y cierre de
   recuperación comparten un bloqueo transaccional PostgreSQL por empresa/requestId.
   El cierre relee identidad, importe, estado, venta y movimiento después del
   bloqueo. Usa READ COMMITTED para ver la transacción que terminó mientras
   esperaba. La identidad cerrada impide nuevas escrituras de su actor original.
   Un caso de otro usuario no puede bloquear una venta del operador.
2. **Auditoría y pagos recibidos.** Se guarda RESOLVED_UNREGISTERED con evento
   individual y prueba tipada. No se crea venta ni movimiento ni se afirma
   ausencia de efectivo/transferencia. Las obligaciones de dinero recibido
   permanecen PENDING con su importe original.
3. **Ticket utilizable después del cierre.** La app archiva el diario completo,
   conserva la prueba incluso ante un rechazo atrasado y avanza la revisión de
   identidad solo para su empresa/usuario/dispositivo/ticket. El carrito se
   conserva; un cobro posterior autorizado por el usuario usa otra identidad.
   La prueba fiscal real registra una factura y su reintento devuelve la misma.
4. **Decisiones manuales.** NOT_PERFORMED comparte el bloqueo y evita que se
   registre después su solicitud original. Las decisiones históricas no reciben
   automáticamente una prueba negativa: el cambio de diario exige una nueva
   consulta bajo bloqueo y solo recibe esa prueba si no existe registro relacionado.
5. **Compatibilidad.** El interruptor global empieza apagado. Cada origen debe
   declarar el protocolo X-Recovery-Closure-Version:1. AUTO_CLOSE_CAPABLE se
   audita sin cambiar el hash ni la identidad del caso antiguo. El barrido de un
   administrador no habilita implícitamente clientes antiguos de otros usuarios.
6. **Cambio de diario en línea/offline.** El identificador del diario puede cambiar
   mientras la identidad financiera es la misma. La comprobación por registro
   valida empresa, actor, operación, importe y turno y conserva el snapshot
   original. Solo una prueba negativa válida permite retirar el diario sucesor;
   un estado todavía OPEN sigue sondeándose. No se fuerza coincidencia positiva
   de un diario distinto ni se reenvía una operación financiera.
7. **Permisos temporales.** El publicador no mantiene un403 permanente: vuelve a
   comprobar el resumen después de quince minutos y no impide revisar otros casos.
   La versión2 del checkpoint reconsidera una vez los rechazos históricos sin
   borrar diarios ni adelantar límites del servidor.400/409/422 estables continúan
   protegidos por snapshot.
8. **Recibos offline y ámbito.** Un resultado negativo atrasado no convierte una
   venta ya sincronizada en conflicto. Las resoluciones locales no eliminan un
   pendiente de otra empresa/usuario. Los estimados retirados no se confunden con
   ventas reales y sus intenciones de inventario dejan de estar pendientes.
9. **Identidad exacta del inventario local.** Se reprodujo en SQLite que el LIKE
   anterior afectaba otra intención cuando la identidad contenía comodines SQL:
   request_% también marcaba request_other. Confirmación y conflicto usan ahora
   la relación exacta con el local_id de la venta, siempre dentro de la empresa.
   No se modifica inventario productivo ni stock real por esta comprobación.
10. **Límite de trabajo.** Hasta25 casos por página y presupuesto de ocho segundos
    entre registros. El cursor vuelve al último caso procesado, sin saltar los
    casos restantes si se agota ese presupuesto.
11. **Caché de comprobación.** Campos malformados y JSON dañado se reconstruyen
    sin borrar diarios financieros. Se mantienen las pausas válidas del servidor;
    un cursor inválido no paraliza indefinidamente el barrido.

## Condiciones para producción

- No se cambió ningún entorno real ni se hizo deploy, release, commit, push o PR.
- No se añadió migración en esta fase. La migración fiscal anterior conserva
  sus requisitos independientes.
- Primero deben desplegarse todas las instancias con el bloqueo/guardia nuevo.
  Mantener apagado RECOVERY_AUTO_CLOSE_UNREGISTERED_ENABLED durante versiones
  mezcladas. Después publicar los clientes compatibles y autorizar por separado
  la configuración productiva.
- Desactivar el interruptor detiene cierres nuevos; no borra pruebas existentes.
  Cualquier rollback posterior debe conservar la guardia de identidades cerradas.
- El procesamiento requiere que una app compatible de la empresa esté ejecutándose
  y conectada. Una app cerrada o sin autorización no certifica resultados remotos.

## Evidencia y validación

Las pruebas usan PostgreSQL real del contenedor desechable propio, protegido por
etiqueta, loopback, puerto y nombre de base. Interfaz y diarios usan SQLite real
con fixtures HTTP. No se utiliza una base compartida. La prueba de rutas HTTP
usa autenticación simulada y valida enrutamiento, versión y CORS; no se presenta
como una prueba de JWT productivo. Las regresiones de auth/tenant se ejecutan
por separado dentro del conjunto backend.

Resultados finales observados:

| Comando ejecutado | Resultado | Evidencia local |
| --- | --- | --- |
| `python .uat/run_cash_batch_unit.py` | 298 suites, 3,474 pruebas PASS; 747 omitidas condicionadas | `.uat/cash-batch-unit/backend-all.log` |
| `python .uat/run_recovery_closure.py` | 107 pruebas PASS con PostgreSQL real, dos suites | `.uat/recovery-closure-pg/closure-atomic-postgres.log` |
| `flutter test --no-pub test/core/offline test/modules/cash test/modules/ventas/checkout_cash_recovery_test.dart test/modules/ventas/sale_attempt_durability_test.dart test/modules/ventas/sale_outcome_classification_test.dart test/features/offline --concurrency=1 --reporter expanded` | 558 PASS; cinco omitidas condicionadas | `.uat/closure-accepted-flutter.log` |
| `flutter test --platform chrome --no-pub test/pending_action_compare_update_web_test.dart --reporter expanded` | Seis PASS | `.uat/closure-browser-accepted.log` |
| `flutter analyze --no-pub` | Sin incidencias | `.uat/closure-static-final-accepted.log` |
| `npm run api:build` | PASS | `.uat/closure-api-accepted.log` |
| `flutter build web --release --no-pub --dart-define=APP_ENV=local --dart-define=API_BASE_URL=http://127.0.0.1:1` | PASS, compilación JavaScript local | `.uat/closure-accepted-web.log` |
| `git diff --check` | PASS | Comprobación terminal final |

Los comandos Flutter se ejecutaron mediante el ejecutable Dart y el snapshot
del SDK instalado, equivalentes al lanzador Flutter. Para las pruebas Chrome,
el SDK Windows devolvía 404 para CanvasKit: se sirvieron sus propios archivos
instalados, sin modificarlos, exclusivamente al origen del navegador de pruebas
identificado por título y puerto. No se operó el navegador personal del usuario.
Las omisiones no se cuentan como comprobaciones realizadas. La compilación web
no es una validación de impresora ni un instalador Windows.

Los fallos iniciales no se ocultaron: un fixture no tenía la nueva interfaz de
bloqueo; otro intentaba cambiar el tipo de una operación existente; un doble de
prueba conservaba el retorno anterior del lote; y la reproducción SQLite mostró
la colisión real de LIKE. Se corrigieron las causas manteniendo los controles
de propiedad, idempotencia y autenticación.

## Archivos

El inventario completo del delta y los hashes frente al checkpoint se conserva
en `.uat/recovery-closure-inventory.json`. Las rutas de esta fase son:

- `apps/api/src/recovery/recovery-review.controller.spec.ts`
- `apps/api/src/recovery/recovery-review.controller.ts`
- `apps/api/src/recovery/recovery-review.service.spec.ts`
- `apps/api/src/recovery/recovery-review.service.ts`
- `apps/api/src/recovery/sale-request-registration.ts`
- `apps/api/src/sales/sales-ecf-atomic-postgres.integration-spec.ts`
- `apps/api/src/sales/sales.service.inventory-optional.spec.ts`
- `apps/api/src/sales/sales.service.ts`
- `apps/fulltech_app/lib/core/offline/offline_store.dart`
- `apps/fulltech_app/lib/core/offline/recovery_review_publisher.dart`
- `apps/fulltech_app/lib/core/offline/recovery_review_repository.dart`
- `apps/fulltech_app/lib/core/offline/sale_registration_closure.dart`
- `apps/fulltech_app/lib/features/offline/recovery_presentation.dart`
- `apps/fulltech_app/lib/features/offline/recovery_reviews_panel.dart`
- `apps/fulltech_app/lib/features/offline/sale_attempt_recovery_screen.dart`
- `apps/fulltech_app/lib/modules/ventas/domain/sale_outcome.dart`
- `apps/fulltech_app/test/core/offline/recovery_review_publisher_test.dart`
- `apps/fulltech_app/test/core/offline/recovery_review_repository_test.dart`
- `apps/fulltech_app/test/features/offline/recovery_reviews_panel_test.dart`
- `apps/fulltech_app/test/pending_action_compare_update_web_test.dart`
- `docs/ARCHITECTURE.md`
- `docs/ENVIRONMENTS.md`
- `docs/PRODUCT_SPEC.md`
- `docs/RELEASE.md`
- `docs/EXECUTION_STATE.md`
- `docs/audits/RECOVERY_AUTOMATION_VERIFICATION_20261212.md`
- `docs/audits/RECOVERY_REQUEST_CLOSURE_PLAN_20261212.md`
- `docs/audits/RECOVERY_REQUEST_CLOSURE_VERIFICATION_20261212.md`

## Dictamen

GO local para los comportamientos delimitados y comprobados. NO-GO para afirmar
autocorrección universal o incidencia productiva cerrada: faltan integración,
despliegue coordinado, cliente compatible, autorización de la configuración y
aceptación con los pendientes reales. Una contradicción financiera exige una
decisión informada, nunca una eliminación automática por antigüedad.
