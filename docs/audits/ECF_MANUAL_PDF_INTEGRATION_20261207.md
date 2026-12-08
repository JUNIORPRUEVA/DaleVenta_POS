# Integración: partidas manuales fiscales y PDF de cotizaciones

## Procedencia y alcance

- Rama de integración: `integration/manual-fiscal-pdf-20261207`.
- Base: `production-main`, `75eb80e683df4fced98c0f7169a8bd1e291bed24`.
- PDF: origen `95d077490`, integrado como `af90e6671`.
- e-CF: origen `548672a9a`, integrado como `d1409d654`.
- Se revisaron y conservaron los cambios de ambos chats en 20 archivos.
- Las únicas diferencias de esos archivos frente a la rama fuente son las
  protecciones de planes de `sales.service.ts` pertenecientes al PR #68,
  todavía abierto. No se incluyeron ni se descartaron: siguen en su rama y PR.
- `git merge-tree --write-tree HEAD 3e34674784ea2ac0c1cf6665b7e59643c48b89a1`
  comprobó que ambas líneas de trabajo se combinan sin conflictos textuales.
- Los tres archivos generados de plugins Windows no forman parte del PR.
- No se incluyen `.env`, bases, tickets privados, credenciales ni artefactos.

## Comportamiento

1. Las partidas manuales pueden declararse como Producto o Servicio si el
   módulo electrónico está activo. La versión revisada exige elección expresa.
2. Si se elige E31/E32 después, se pide clasificar lo que falte antes del POST.
3. La clasificación viaja en el intento y se congela en la venta. No implica
   descontar inventario. Un cliente antiguo sin clasificación recibe rechazo.
4. Ese rechazo definitivo libera solo su intento. Los timeouts, conflictos de
   inventario y resultados inciertos conservan las protecciones existentes.
5. Recuperar un ticket conserva su intención E31/E32. Perder disponibilidad
   fiscal bloquea el cobro y no lo convierte silenciosamente en Normal.
6. El PDF usa el descuento comercial registrado, sin sumar ITBIS incluido al
   descuento. Se preservan precios, impuestos y totales del modelo existente.

## Publicación y límites

- Sin migraciones, seeds, reparaciones de datos, merge ni despliegue automático.
- Publicar primero el backend que admite `manualItemType`; después actualizar
  la PWA y distribuir la versión instalada correspondiente. Abrir el debug de
  Flutter no actualiza el backend productivo ni la instalación de los clientes.
- El pendiente histórico y la venta NORMAL de RD$23,300 no se eliminan,
  convierten ni recobran por esta integración. Requieren una revisión autorizada
  separada y comprobación del pago real para evitar duplicados.
- Las pruebas fiscales usan PostgreSQL local y JSON real sin envío externo.
  No acreditan aceptación de un comprobante por DGII.
- Tras publicar: validar versiones y salud; comprobar la selección y el
  bloqueo previo; revisar el caso histórico antes de cualquier nueva emisión.
- Rollback: volver a los artefactos anteriores de app/backend. No restaurar
  ni modificar la base como parte de este rollback de código.

## Evidencias

Las pruebas de origen y los detalles funcionales se conservan en
`ECF_MANUAL_ITEM_CLASSIFICATION_20261207.md` y
`QUOTE_PDF_DISCOUNT_20261206.md`. La validación integrada se registra al
terminar en la descripción del PR, junto con sus controles de GitHub Actions.
