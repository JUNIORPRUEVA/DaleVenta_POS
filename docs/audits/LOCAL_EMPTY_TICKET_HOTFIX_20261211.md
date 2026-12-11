# Conservación de tickets vacíos locales — 11/12/2026

## Alcance y causa verificada

Base: `production-main` en `abd5ac959ae2853eb3a3f105641406c45f65f2af`.
Rama aislada: `agent/ticket-vacio-hotfix-20261211`.

El botón de nuevo ticket creaba un borrador vacío y programaba su persistencia.
El servidor excluye correctamente los tickets vírgenes del estado compartido.
Sin embargo, el editor aplicaba esa misma exclusión al fusionar la respuesta con
sus propios borradores. Un ticket recién creado desaparecía y se seleccionaba
otro con contenido. La restauración del caché repetía la misma pérdida de la
pestaña vacía cuando había estado remoto.

Reproducción aislada con la función anterior: nuevo ticket local conservado =
false; selección local conservada = false; ticket existente con contenido = true.
No se usaron datos de clientes ni operaciones financieras.

## Corrección mínima

- La fusión permite conservar explícitamente los tickets vírgenes locales.
- Solo el editor y la restauración local activan esa opción.
- La fusión compartida conserva su comportamiento anterior: los tickets vacíos
  de otro equipo no se incorporan como pestañas fantasma.
- Las eliminaciones explícitas siguen las reglas de fecha existentes.
- El cierre confirmado por el servidor prevalece incluso sobre ediciones
  locales con fecha futura; el cambio no permite recobrar un ticket liquidado.
- El filtro de empresa se aplica antes de elegir qué identidades conservar.

No cambia ningún endpoint, contrato financiero, esquema, migración, licencia,
numeración fiscal ni regla de caja. Con la autorización posterior del propietario
para preparar el PR y la publicación, `pubspec.yaml` pasa a `1.0.11+156`.
No se sobrescribe el instalador 155 publicado. La entrega requiere el candidato
156, revisión y controles del PR antes de su integración y publicación.

## Criterios de aceptación

1. Crear varias pestañas vacías consecutivas conserva la pestaña seleccionada.
2. Guardar, recibir una respuesta remota y refrescar periódicamente no cambia
   el editor al carrito anterior.
3. Restaurar desde caché conserva la selección local vacía y los tickets remotos
   con contenido.
4. Agregar contenido permite compartir el ticket; los tickets vacíos ajenos no
   se importan.
5. Los tickets eliminados o cobrados no reaparecen por esta excepción local.
6. No se incorpora un ticket que declare otra empresa.

## Pruebas y límites

Pruebas unitarias de fusión y restauración; prueba funcional de widget de
Windows con creación mediante el botón visible «+ / Nuevo ticket», el footer
real del editor dentro de GoRouter, SQLite real en un directorio temporal propio
y adaptador HTTP simulado que reproduce el filtrado compartido. La prueba
comprueba escrituras, consultas y el refresco de dos minutos, además de verificar
que el carrito anterior no vuelve a seleccionarse, que el contador aumenta con
cada creación y que la pestaña activa se mantiene después del refresco.

La primera ejecución del nuevo widget falló porque no había SQLite configurado
en su fixture. Se añadió una base local aislada y se repitió la prueba con éxito;
no se modificó la implementación para evitar el fallo del entorno de prueba.

La diferencia concreta de cantidad entre un teléfono y Windows no se atribuye
solo a este defecto sin comprobar empresa, versiones y contenido de los tickets.
El refresco periódico actual es de dos minutos; no se presenta como actualización
instantánea mediante un evento. No se han borrado ni modificado datos productivos.

## Resultado de validación local

- `flutter pub get`: PASS, sin actualizar dependencias.
- `flutter analyze --no-pub`: PASS, sin incidencias (22.1 s en la comprobación final).
- `flutter test --no-pub test/modules/cotizaciones test/features/price_lists test/modules/ventas test/core/offline --concurrency=1 --reporter compact`:
  749 pruebas aprobadas, 5 omitidas por condiciones explícitas, sin fallos (2 min 36 s).
- `flutter build windows --release --no-pub`: PASS (224.2 s).
- `git diff --check`: PASS.

Las cinco omisiones preexistentes son dos casos de autosincronización HTTP,
un caso de mayoreo HTTP, la copia SQLite UAT y el proceso hijo de fase 16.
Exigen respectivamente sus entornos HTTP locales opt-in, una copia UAT concreta
o la invocación del worker por su proceso padre. No se presentan como ejecutadas.
La prueba nueva de tickets sí se ejecutó y aprobó dentro de esta regresión.

Los únicos cambios funcionales productivos son la función de fusión Dart y
sus dos llamadas desde el editor/restauración; se añade el identificador de
versión 156 para la siguiente entrega. El resto son pruebas e informe.
No hay cambios en backend, Prisma, dependencias ni configuración productiva.

GO para la corrección local validada. La publicación todavía requiere el
checkpoint Git/PR, controles del candidato y aceptación de la nueva entrega;
no se afirma una actualización instalada ni una prueba externa entre dos
dispositivos reales. No hay push, merge, despliegue ni publicación implícitos.

## Aclaración pendiente antes de distribuir

El propietario indica que todavía ve «el problema de antes». La aplicación
instalada continúa en 155: este hotfix aún no está instalado. Se solicitó
distinguir si observa la desaparición del ticket o un rechazo al cobrar otra
factura E31 y aportar el mensaje exacto. Este cambio no se presenta como solución
de un rechazo fiscal todavía no identificado. Se permite preparar el PR para
revisión; se mantiene NO-GO de distribución hasta aclarar esa observación.
