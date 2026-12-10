# Inventario y simplificación del Centro de recuperación

**Fecha:** 2026-12-08
**Rama:** `agent/sales-outcome-contract-20261208`
**Regla:** nada se elimina sin demostrar que no aporta seguridad. Este documento
inventaría; los cambios propuestos no se han aplicado salvo donde se indica.

---

## 1. Elementos actuales (pantalla `sale_attempt_recovery_screen.dart`)

| Elemento | Qué hace | Decisión |
| --- | --- | --- |
| Puerta «Acceso de administrador» (no ADMIN) | Impide que un cajero cierre incidencias | **Conservar** (seguridad) |
| Cabecera «Pendientes» + botón Sincronizar | Fuerza una pasada de la cola y de la reconciliación | **Simplificar**: el botón sigue siendo útil, pero la sincronización ya es automática; mantenerlo como acción manual secundaria |
| Métricas (servidor accesible, pendientes, reintentables, bloqueadas, por revisar) | Estado agregado | **Simplificar**: mostrar solo «N ventas pendientes de sincronización» y el estado de conexión; el resto es diagnóstico |
| `RecoveryStatusCard` (motor de reconciliación) | Backoff, próximos intentos | **Conservar como interno**: visible solo si hay incidencias reales; nunca en el camino normal |
| `RecoveryReviewsPanel` («Por comprobar») | Casos publicados en el servidor | **Conservar**: es la evidencia compartida entre dispositivos; solo aparece con casos abiertos |
| `ReconciliationObligationsPanel` | Obligaciones de conciliación (dinero declarado) | **Conservar** (seguridad financiera) |
| «Cobros por confirmar» (intentos `sales.attempt`) | Verificar / Eliminar pendiente / Hacer el cobro de nuevo | **Conservar**: solo para operaciones realmente inciertas. Un rechazo definitivo ya **no llega aquí** (se libera antes de crear el intento) |
| «Operaciones» (`sales.create`, `sales.return`, caja) | Comprobar / Marcar como no realizada | **Conservar**, pero solo para estados que exigen decisión humana (`requires_action`, `conflict`) |
| «Revisiones finalizadas» (plegable) | Historial de decisiones | **Conservar como interno**: útil para auditoría, cerrado por defecto |
| Estado vacío «Todo en orden» | Confirma que no hay nada pendiente | **Conservar** |
| Botones «Verificar ahora» repetidos | Permiten reintentar la consulta | **Simplificar**: la verificación ya es automática (arranque, reconexión, primer plano, temporizador); dejar una sola acción manual por incidencia |

## 2. Qué NO debe aparecer (y ya no aparece)

| Caso | Antes | Ahora |
| --- | --- | --- |
| Rechazo por existencias (`INSUFFICIENT_WAREHOUSE_STOCK`) | Cobro por confirmar + incidencia | **No se crea**: se libera el intento, se registra `AUTO_DEFINITIVELY_REJECTED` y se muestra el motivo al cajero |
| Error de validación (400/401/403/404/422) | Podía quedar como intento | Se libera el intento |
| Clasificación fiscal pendiente (`ECF_LINE_CLASSIFICATION_UNCONFIRMED`) | Intentó conservarse | Se libera y se pide clasificar en el ticket |
| Venta confirmada por el servidor | Se retiraba al verificar | Se retira **automáticamente** al reconciliar |

## 3. Qué debe automatizarse (ya está implementado o verificado)

| Mecanismo | Estado |
| --- | --- |
| Reintento de la cola con backoff y single-flight | Implementado (`SyncQueueService`) |
| Reconciliación al arrancar, al volver a primer plano y por temporizador | Implementado (`main.dart`: `AppLifecycleState.resumed` → `processPending`; motor con triggers `startup`, `connectivityRestored`, `syncCompleted`, `periodic`) |
| Retirada del pendiente al confirmarse | Implementado (`resolveSaleAttemptAtomically`; probado en SQLite y PostgreSQL) |
| No bloquear ventas nuevas por una incidencia individual | Implementado (huella por contenido; probado) |

## 4. Qué se propone cambiar (pendiente de autorización)

1. **Sustituir las cinco métricas por dos**: «N ventas pendientes de
   sincronización» y «estado de conexión». El detalle técnico queda en el
   registro de diagnóstico.
2. **Unificar la acción manual**: una sola «Verificar» por incidencia (hoy hay
   botones equivalentes en dos listas).
3. **Ocultar «Revisiones finalizadas»** detrás de un desplegable cerrado por
   defecto (hoy ya es un `ExpansionTile`, se mantiene).
4. **No cambiar** ningún mecanismo interno de persistencia, auditoría ni
   seguridad: no se elimina evidencia ni se ocultan conflictos pendientes.

Ninguno de estos cambios se ha aplicado: requieren una decisión de producto y
una prueba visual en las cuatro plataformas.
