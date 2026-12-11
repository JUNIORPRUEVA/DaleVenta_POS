# Publicadores globales y cierre de integración FullPOS — 2026-12-10

## Autorización y alcance

El propietario autorizó restringir los publicadores de actualizaciones globales,
publicar el candidato revisado y realizar el merge después de pasar sus controles.
El propietario conserva el despliegue. No se interpreta esta autorización como
permiso para emitir comprobantes, reiniciar servicios, alterar datos comerciales
o ejecutar migraciones productivas automáticamente.

## Protección añadida

Todas las rutas de AppUpdateReleasesController mantienen JWT y RolesGuard y
añaden AppReleasePublisherGuard. Solo un usuario autenticado con role ADMIN y
su ID exacto en APP_RELEASE_PUBLISHER_USER_IDS puede crear, listar, consultar,
editar, publicar, revocar o ejecutar retención global. No se aceptan sustitutos
por empresa, cabeceras, cuerpo o prefijos del ID. Una configuración ausente,
vacía, no textual o con comodín no habilita publicadores.

AppUpdatesController conserva el manifiesto y la descarga públicos. No cambia
el permiso para instalar actualizaciones ni los permisos de negocio. La guardia
no añade consultas a base de datos: la estrategia JWT existente ya valida la
sesión, bloqueo y rol efectivo del usuario. No se cambia esa estrategia.

La lista es configuración del servidor, no una clave de proveedor. Se debe
confirmar el correo del propietario, resolver el ID exacto de su cuenta y
preparar esa identidad antes del deploy; no colocar IDs de administradores
clientes ni permitir '*'. No se publican aquí identidades productivas.

## Pruebas ejecutadas en el worktree de escritura

- API build: PASS, C:/t/fullpos-publisher-build.log.
- Cuatro suites enfocadas: 76 PASS, C:/t/fullpos-publisher-focused.log.
  Incluyen las siete rutas administrativas con JWT válido de publicador,
  otro administrador y sin JWT; role CAJERO no se promueve por aparecer en
  la lista. La lista ausente/comodín rechaza; el manifiesto/descarga públicos
  siguen funcionando. Son HTTP/Nest y firmas JWT reales con principal de
  laboratorio; base de usuarios/servicio de publicaciones simulados, sin datos
  o servicios productivos.
- Backend general: 3343 PASS, 654 omitidas; 292 suites aprobadas y 62 omitidas,
  C:/t/fullpos-publisher-full-api.log. Las omitidas no cuentan como ejecutadas.
- Las evidencias de navegación (916 PASS, 1 omitida, Windows y web) y del updater
  están en los informes enlazados. CI y pruebas del candidato limpio se registran
  separadamente; no se confunden con estos resultados previos.

## Matriz de conservación

| Trabajo | Fuente revisada | Destino previsto |
| --- | --- | --- |
| PDF de cotización, partidas manuales y fiscal previo | PR #69 / production-main 8cc2b2e32 | Conservar desde la base |
| Planes, extras, cuotas E31/E32/E34, versiones y updater anterior | PR #68; ya reunido en PR #71 | Conservar, no hacer merge separado de #68 |
| Recuperación, tickets entre equipos y trabajo de Copilot | PR #71 f0a63bfb1, árbol igual a 58a308c51 | Conservar todos sus archivos |
| Cobro único y correcciones fiscales posteriores | 8c4a546cf, ec7bbbadf | Incorporar con migración aditiva local ensayada |
| Centro de recuperación y cierre de evidencia | 7834f8dcf, 740e12e4b | Incorporar completos |
| Aviso de versiones, recuperación y Guardian | 1cde68e20 | Incorporar completo |
| Salida de historial con permisos restringidos | 630be46f7 | Incorporar completo |
| Control de publicadores globales | Commit local de esta fase | Incorporar con pruebas y documentación |
| Variantes antiguas, configuraciones y backups locales | Inventario previo y archive/pending-local-20261210 | Preservar; no sobrescribir el producto con versiones obsoletas |

Se renovó la revisión de los 135 worktrees del inventario anterior: todos
siguen presentes y solo el worktree de este chat presenta commits/código
posteriores al checkpoint. La rama limpia adicional del PR #71 se revisa por
separado antes de integrar. Evidencia local ignorada:
.uat/final-worktree-refresh.json. Los originales y sus commits no se eliminan.

## Puertas pendientes de publicación

1. Actualizar el candidato limpio de PR #71 sin trasladar contraseñas históricas
   de fixtures ni hacer force-push; comprobar igualdad del árbol con el escritor.
2. Validar el árbol integrado, publicar la rama con autorización vigente y esperar
   los controles exactos de su HEAD. Hacer merge únicamente si todo está aprobado.
3. Verificar el estado real de la migración aditiva
   20261210150000_shared_ticket_checkout_identity antes de preparar deploy. Añade
   una columna nullable y un índice; no rellena ni cambia ventas históricas. Su
   aplicación productiva exige revisión y autorización específica, no automática.
4. Confirmar publicador, preparar imágenes inmutables verificadas y la fuente
   de EasyPanel conservando variables, credenciales y volúmenes. No desplegar.
5. Conservar el plan de compatibilidad: las aplicaciones antiguas que no mandan
   identidad de ticket no pueden realizar nuevos cobros POS seguros. Se requiere
   coordinar la actualización de clientes; no ocultar ese requisito al propietario.

Estado: validación local de la protección aprobada. NO-GO de despliegue hasta
cerrar estos pasos; no se presenta un control remoto anterior como actual.
