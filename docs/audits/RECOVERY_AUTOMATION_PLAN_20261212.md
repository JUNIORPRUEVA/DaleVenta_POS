# Recuperación automática: plan local

## Requisito y aceptación

Confirmar automáticamente operaciones existentes con la identidad, empresa,
actor, turno e importe originales. Revisar también avisos que sobrevivan a la
eliminación del diario local. Proporcionar una sola comprobación en grupo en la
pantalla. Conservar auditoría, límites, aislamiento y control de concurrencia.

## Auditoría

El publicador solo visita diarios locales. Si publica antes del commit de una
venta y la respuesta exitosa retira ese diario, el caso OPEN del servidor queda
sin nuevas comprobaciones automáticas. Una consulta por lotes al servidor puede
reconciliarlo aunque ya no exista el diario original.

Tres horas sin encontrar una venta no demuestran ausencia de pago ni impiden
un POST atrasado. No se habilitará eliminación por antigüedad o ausencia sin
prueba durable y exclusión transaccional contra solicitudes atrasadas. Los
rechazos definitivos ya manejados por checkout conservan su tratamiento.

## Implementación prevista

1. Comprobación automática paginada de casos del servidor: solo confirmación
   exacta, transacción y evento existentes, sin reenviar operaciones financieras.
2. Sondeo persistente por empresa/usuario desde el publicador, incluso sin
   diarios locales; pausa ante fallos y respeto de Retry-After.
3. Una acción en la pantalla para comprobar los registros locales y de empresa.
4. Pruebas de casos huérfanos, paginación, ámbito, concurrencia, fallos y lotes.

## Fuera de alcance productivo

No despliegue, release, push, migración ni reparación de empresas reales.
Estado inicial: implementación y validación pendientes.
