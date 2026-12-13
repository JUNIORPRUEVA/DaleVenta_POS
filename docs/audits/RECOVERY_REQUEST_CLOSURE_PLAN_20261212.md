# Cierre técnico automático de intentos — plan local

Autorización: petición del usuario de terminar la recuperación autónoma y
comprobarla profundamente. Checkpoint previo de132 rutas, sin producción.

## Auditoría y aceptación

La confirmación positiva está implementada. Para retirar un intento ausente se
necesita una decisión durable y exclusión contra todos los POST atrasados que
usan su identidad. No se puede inferir ausencia de pago externo del historial.

Se implementará RESOLVED_UNREGISTERED, distinto de NOT_PERFORMED. Después de
tres horas desde la primera evidencia guardada por el servidor, una transacción
comprobará que no exista venta ni movimiento relacionado y cerrará la identidad.
La creación de ventas compartirá el bloqueo PostgreSQL por empresa/requestId
y rechazará identidades cerradas antes de cualquier escritura financiera.
Reintentos de ventas ya registradas conservarán su recibo idempotente.

La app archivará el intento únicamente con prueba tipada de ese cierre y
coincidencia de empresa/actor/identidad/importe; conservará payload y auditoría.
No habrá cobro ni reenvío automático. Los pagos declarados mantendrán sus
obligaciones administrativas. Casos contradictorios permanecen protegidos.

## Verificación

Límite de tres horas y reloj del servidor; solicitud atrasada en ambos órdenes;
rollback; dos verificadores concurrentes; multitenancy; confirmación positiva;
respuesta incompleta/antigua; persistencia y UI; regresión fiscal/caja/ventas.
La prueba PostgreSQL real debe probar el bloqueo compartido. No se publicará ni
se migrará producción durante esta fase. No se promete corrección autónoma de
cualquier anomalía contable sin evidencia suficiente.
