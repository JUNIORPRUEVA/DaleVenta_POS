# Updater Windows: revalidación y plan de aviso de publicación

## Alcance y estado

Solicitud del propietario: comprobar los errores recurrentes del updater y
preparar una detección por aviso interno al publicar una versión. Fase actual:
AUDIT → PLAN, sin cambios en el código de aplicación ni producción. Se respeta
AGENTS.md §6 para la aprobación del paso a implementación de este cambio de
publicación. No hay push, PR, release, instalación ni deploy.

Worktree propio: `C:/t/fp-final-review-20261210`.
Checkpoint previo: `740e12e4b`. Árbol limpio al comenzar.

## Hechos verificados el 10/12/2026

1. `git fetch origin production-main` confirmó la base remota
   `8cc2b2e32a6c85618bbcbfa093c37f4aa784db67` (PR #69).
   El commit `33b49fc89` de recuperación del updater está conservado en esta
   rama y en `origin/agent/updater-recovery-20261204`, pero no en production-main.
   El diff de updater/lifecycle/NGINX frente a esa base tiene ocho archivos,
   320 inserciones y 40 eliminaciones. No se perdió esa solución; falta integrar
   y distribuirla de forma revisada.
2. GET público al backend principal `/api/app-updates/check`: HTTP 200 JSON.
   Ofrece Windows stable 1.0.9, build 153 a una instalación anterior; con build
   153 responde `updateAvailable: false`, como corresponde.
3. GET público a `https://fullposcloud.fulltechrd.com/desktop-updates/check`:
   HTTP 200, `Content-Type: text/html`, 30.407 bytes. No es el contrato JSON del
   updater. La ruta de respaldo NO está operativa en esa superficie desplegada.
   No se atribuye por ello una causa DNS concreta a todos los clientes.
4. Se descargó el instalador público ofrecido, sin ejecutarlo:
   43.034.189 bytes; tamaño y SHA256 coinciden con el manifiesto. El manifiesto
   declara `signed: false`; no se verificó instalación ni se concedió una nueva
   excepción de publicación sin firma.
   Copia ignorada: `.uat/updater-audit-20261210/package-not-executed.exe`.
   No se guardó ni imprimió la URL de descarga ni credenciales en este informe.
5. La publicación actual (`AppUpdatesService.publishRelease`) confirma la fila
   PUBLISHED y ejecuta retención. No emite un aviso de nueva versión a las apps.
6. El cliente comprueba al arrancar y al reanudar, con throttle de 30 minutos
   tras éxito. La rama corregida reintenta errores transitorios con espera
   creciente, single-flight y pausa en segundo plano. No existe una consulta
   continua de éxito cada pocos segundos.
7. Ya existe Socket.IO autenticado y el relay de operaciones. Puede reutilizarse
   sin abrir sockets nuevos ni crear una tabla por empresa para versiones globales.
8. La rama mantiene descarga en segundo plano, controles de tamaño/hash/firma,
   conservación de archivos preparados e instalación solicitada por el usuario
   con barrera de operaciones críticas. No se propone reemplazar ese flujo.

## Pruebas repetidas

Desde `apps/fulltech_app`:

```text
flutter test --no-pub test/core/app_update test/core/lifecycle test/core/api --concurrency=1
145 PASS, 2 omitidas opt-in, 0 FAIL (18 s).
Log: C:/t/fp-updater-final-audit-tests.log
```

Las lecturas públicas y la descarga son comprobaciones externas reales de solo
lectura. Las pruebas anteriores contienen adaptadores/servidores locales según
su fixture; no simulan una avería del DNS en el equipo de un cliente real.
No se ejecutaron nuevamente los bancos nativos ni NGINX Docker en esta fase.

## Plan mínimo para implementación local

1. Conservar toda la recuperación ya existente. Añadir una regresión para el
   caso real de respaldo que entrega HTML 200 después de un fallo transitorio
   del primario: nunca aceptar ese HTML como manifiesto, ni perder la posibilidad
   de recuperación del error inicial. Mantener bloqueo ante TLS, credenciales,
   redirecciones y manifiestos inválidos del primario; no relajar la validación.
2. Emitir una señal mínima de versión Windows/stable global solamente después
   del commit de publicación. La señal contiene identidad/tipo/build, sin URLs
   de descarga, tokens, licencias ni información de empresas. No difundir releases
   de prueba, borradores ni información de pilotos a todos los negocios. Un fallo
   de entrega no debe cambiar el resultado de publicación ya confirmado.
3. Recibir esa señal mediante el canal autenticado existente. Ignorar plataformas
   ajenas, builds iguales/inferiores al instalado y duplicados. Una versión nueva
   dispara una consulta del manifiesto autoritativo, con agrupación/jitter para
   evitar consultas simultáneas de todos los equipos. No ejecutar el instalador
   ni confiar en una URL recibida por socket.
4. Conservar una comprobación al arrancar/reconectar y una red de seguridad poco
   frecuente (propuesta: seis horas, solo en primer plano). Esto cubre eventos
   perdidos y conexiones realtime que fallen. Reducir consultas exitosas al
   reanudar; no crear un polling por segundo ni por producto/venta.
5. Mantener una única indicación por build mediante el control de actualización
   existente. Descargar/verificar conforme al flujo existente; el usuario pulsa
   Actualizar y la barrera de cobro/impresión/sincronización protege la instalación.
   Tras actualizar, no volver a avisar por ese build. Los fallos de conectividad
   no deben interrumpir ventas ni perder archivos preparados.

Archivos previstos: servicios/módulo de app-updates y relay existente del API;
conexión realtime, controlador updater y wiring de arranque/lifecycle de Flutter;
sus tests. Sin Prisma, migraciones, licencias, fiscal, credenciales ni DNS.
NGINX ya contiene la ruta en la rama: validar su publicación posterior, sin
reconstruirla ni dar por hecho que está desplegada.

## Criterios de aceptación de la siguiente fase

- Publicación confirmada genera aviso; publicación fallida/borrador no lo genera.
- Clientes actualizados y eventos repetidos no descargan ni notifican otra vez.
- Un equipo desconectado detecta el release al reconectar sin necesitar un nuevo
  evento de publicación. Sin autenticación/realtime conserva arranque/manual.
- DNS/timeout/503/HTML del respaldo: recuperación acotada, sin bloquear el POS.
- Archivo truncado, hash incorrecto, TLS inválido o firma no permitida: no instalar.
- Instalación requiere acción del usuario y espera el estado seguro del POS.
- Ensayos reales locales de API→socket→Flutter→descarga, Windows nativo y proxy
  NGINX; análisis/build/tests sobre la versión integrada. Nada real se instala
  en el equipo del cliente ni se modifica producción durante esas pruebas.

## Límites y publicación posterior

Las notificaciones no corrigen por sí solas un DNS averiado, un servidor caído,
permisos de escritura o un instalador bloqueado por el equipo. La incidencia de
permisos de Siarah descrita en la auditoría anterior sigue siendo distinta del
fallo de DNS. Sin acceso al equipo afectado no se afirma su causa original.

Para entregar la solución harán falta PR/CI, API+PWA con la ruta correcta y un
nuevo release Windows oficial desde el merge revisado. La instalación antigua
no recibe estas correcciones por cambiar solamente el backend o la PWA.

Estado: **AUDIT/PLAN completos; NO-GO para declarar el updater cerrado o publicar**
hasta implementar/validar el aviso y completar las puertas de publicación.

## Contraste con Guardian productivo solicitado por el propietario

Lectura autorizada por SSH el 10/12/2026, sin exponer credenciales. Prisma en
transacción `SET TRANSACTION READ ONLY`, consultas de incidentes filtradas por
empresa y salida limitada a agregados/clasificaciones. No se llamó a endpoints
administrativos que escriben access logs; no se modificaron estados, alertas,
configuración ni datos. La lectura cubre el inventario actualmente conservado
en Guardian de FullPOS, no el historial privado de WhatsApp del propietario.

Inventario completo: **51 incidentes, 47 registros de envío**, cinco empresas.
Los estados del canal son 46 ACCEPTED y uno DELIVERED. `sentAt`/ACCEPTED acredita
el envío/aceptación por el canal, no confirma lectura por el destinatario.

Clasificación confirmada del updater (35 incidentes, 35 envíos):

| Evidencia técnica | Cantidad | Cobertura de la solución candidata |
| --- | ---: | --- |
| DNS / resolución de host | 28 | Reintentos, ruta alternativa y recuperación; no repara por sí sola el DNS del cliente ni una caída del servidor |
| Timeout | 5 | Recuperación acotada; no garantiza conexión si la red/servidor siguen indisponibles |
| Archivo de estado: rename bloqueado (OS 32) / delete denegado (OS 5) | 2 | Aislamiento evita romper el POS; no demuestra corregidos el bloqueo y los permisos del equipo |

Por empresa: LANOTABAR 29, SIJO TELA 2, FULLTECH 1, Antonio Celulares 1,
Siarah Beer & Café 2. Versiones que originaron los avisos: 30 en 1.0.9+153,
dos en 1.0.8+152, uno en 1.0.9+154 y dos en 1.0.6+150. No son evidencia de
fracaso de un nuevo release que aún no se ha publicado con esta corrección.
Último incidente updater conservado: LANOTABAR, 09/12/2026 22:41 (UTC−4).

Otros envíos: nueve de Abrir turno, tres ajenos al updater. Las trazas de caja
pasan por `UpdateCriticalOperationGate`, pero eso NO convierte el error de caja
en un fallo del updater. Un primer filtro amplio detectó 44 candidatos; el
contraste con operación/módulo y funciones responsables excluyó esos nueve,
dejando 35 confirmados. No se atribuye su solución al parche de actualizaciones.

Hallazgo adicional de ruido:

- SIJO tiene dos incidentes del mismo fingerprint; LANOTABAR tiene 29 de una
  misma familia de stack. Cada incidente updater tiene su propio envío inicial.
- `AppErrorReporter.record` limita el aviso visual por categoría/día, pero
  `_remember` sigue emitiendo observabilidad para Guardian. La deduplicación de
  `dedupeKey` del cliente dura dos minutos, no un día completo de telemetría.
- `GuardianAlertsService` deduplica `guardian:alert:initial:<incident.id>`:
  protege contra duplicar el envío del mismo incidente, pero no agrupa por sí
  sola sucesivos incidentes nuevos del mismo patrón de updater.

Por tanto, los cambios actuales NO garantizan que cesen los mensajes al
administrador. Los reintentos automáticos pueden seguir reportando nuevas
incidencias si la avería persiste. Ocultar avisos visuales o desactivar Guardian
no es una corrección de ese problema.

Ampliación concreta del plan a revisar antes de implementar:

1. Agrupar avisos repetidos SOLO del updater por empresa/dispositivo y causa,
   con ventana acotada y conservación de cada ocurrencia técnica/contador.
   Distinguir un fallo transitorio recuperado de una indisponibilidad persistente;
   conservar la alerta inicial/persistente y cambios de gravedad. No ocultar
   seguridad, integridad, caja, fiscal ni el resto de Guardian.
2. Probar conflictos OS 32 y acceso OS 5 del estado del updater: escritura
   serializada/reintento transitorio acotado, conservación del estado recuperable
   y confirmación durable antes de anunciar un instalador listo. No ampliar ACL
   globales ni ejecutar como administrador automáticamente.
3. Tras publicación y actualización controladas, contrastar versión instalada y
   nuevas incidencias. Sin esa observación no declarar resueltas las alertas
   históricas ni prometer ausencia total de mensajes.

No se ejecutaron pruebas nuevas de implementación en esta lectura de Guardian.
Las 145 pruebas del apartado anterior son evidencia de la revisión previa; no
prueban una política de agrupación de alertas que aún no existe.
