# Tutorial dentro de la bienvenida

La tarjeta abría el video con `safeOpenUrl`, por eso el navegador lo mostraba fuera de la aplicación. Esta corrección sustituye únicamente esa acción por un reproductor dentro del espacio 16:9 existente. El enlace al portal de la DGII conserva su comportamiento.

## Comportamiento

- Carga bajo petición: no descarga el video antes de pulsar su botón.
- Reproduce en la propia tarjeta, sin ventana externa ni diálogo.
- Controles de pausa/reproducción, avance y sonido.
- Mensaje breve y reintento en errores o carga superior a 30 segundos.
- Cancela la espera y libera el controlador al salir, cambiar el enlace o desaparecer la tarjeta. El navegador puede exigir un segundo gesto para autorizar audio; el botón queda en el reproductor.
- No expone enlaces firmados en errores ni registros.
- Usa video_player 2.11.1 ya instalado; no añade dependencias, variables, rutas API ni migraciones.

## Evidencia

- Pruebas de widgets con plataforma de video simulada: reproducción, pausa, avance, sonido, error/reintento, renovación de URL, liberación durante carga y tamaños 320/390/1280 px. El archivo añade también tiempo de espera y rechazo de URL inválida.
- `flutter test --no-pub test/features/ecf`: suite e-CF completa final, 522 pruebas aprobadas.
- Análisis de los tres archivos de implementación/prueba: sin problemas.
- `flutter analyze --no-pub` de la app completa: sin problemas.
- `flutter test --no-pub test/features/ecf/ecf_inline_tutorial_video_test.dart`: 9 pruebas aprobadas en la versión final.
- Compilación web de la vista de bienvenida: correcta.
- `flutter build web --release --no-pub --no-wasm-dry-run` de `lib/main.dart`: correcta, 111,2 segundos. Es comprobación local; no se publicó esa salida ni se utilizó como imagen productiva.
- Verificación visual/funcional real en Chrome con el MP4 completo local del tutorial: se observó reproducción dentro de la bienvenida, barra de avance, audio activo y duración 4:11; no se abrió otra pestaña ni ventana. Vista aislada en localhost, sin API ni empresas reales.
- No se presenta esta prueba local como reproducción desde R2 en una PWA ya publicada. La lectura real de R2 fue verificada en la publicación anterior; la comprobación conjunta tras desplegar esta nueva PWA sigue pendiente.
- Android/iPhone/Windows no tienen una nueva prueba física de reproducción en esta tarea; las pruebas de widgets y la compilación web no la sustituyen.

## Publicación

Este cambio corresponde al cliente: requiere publicar la PWA actualizada después del PR y sus controles. El backend ya publicado y el objeto del video se conservan. Para aplicaciones instaladas se necesita su actualización correspondiente; no se cambia producción ni se publican tiendas desde esta tarea.

El código de impresión, los datos fiscales y el proceso de postulación no cambian.

## Incidencias de validación resueltas

El doble de video inicial no implementaba el avance y sus expectativas de liberación no esperaban la cancelación asíncrona real del plugin. Se completó el doble y se espera explícitamente su señal de liberación, conservando las aserciones. Esa comprobación también detectó un temporizador de carga pendiente al abandonar la pantalla; se corrigió cancelando la espera junto con el controlador. No se desactivaron pruebas ni se ocultó el fallo.

Las páginas de documentación web del paquete no fueron accesibles desde la herramienta de consulta; se revisaron la documentación y las firmas de la versión 2.11.1 instalada. El acceso al navegador por extensión tampoco estaba disponible: la comprobación real se realizó controlando Chrome nativo, sobre localhost.
