# Auditoría OFFLINE SAFE 48H — funcionamiento actual y alternativas

**Fecha:** 2026-12-08
**Rama:** `agent/sales-outcome-contract-20261208`
**Alcance:** auditoría de código y pruebas. **No se ha cambiado ninguna política offline.**

---

## 1. Qué garantiza hoy la política (verificado en código)

`apps/fulltech_app/lib/core/offline/offline_emergency_policy.dart`

| Regla | Evidencia |
| --- | --- |
| Ventana máxima sin internet: **48 h** | `maxOfflineDuration = Duration(hours: 48)` |
| Tolerancia a retroceso de reloj: **5 min** | `clockRollbackTolerance = Duration(minutes: 5)` |
| Versión de política | `policyVersion = 'offline-safe-48h.v1'` |
| Exige una validación real del servidor previa | `recordServerValidation*` guarda `validUntilUtc` y `allowedOperations` |
| Solo se habilita el protocolo avanzado si el servidor declara capacidades | `supportsAdvancedProtocol`: `protocolVersion == 2`, `productOperationId`, `productPayloadHash`, `inventoryOperationId`, `inventoryPayloadHash`, `stableProductIdentity`, `dependentSync` |
| Operaciones permitidas por defecto | `allowedOperations = ['sales.create']` |
| Al vencer, se bloquea con mensaje explícito | «Venció el permiso para vender sin internet (máximo 48 horas)…» |

Consecuencia: una venta offline **no es un reintento ciego**. Solo se permite
cuando el equipo tiene una validación reciente del servidor y el protocolo
declara identidad de operación estable y dependencias de sincronización.

---

## 2. Qué ocurre cuando se cobra sin internet

1. El intento se reserva ANTES de enviar (`sales.attempt`) y la venta offline se
   guarda de forma atómica en SQLite (`saveOfflineSaleAtomically`) con su
   `clientRequestId`, empresa, usuario, terminal, almacén y **sesión de caja de
   origen** (`originCashSessionId`).
2. El movimiento de caja y la venta quedan enlazados por esa sesión original.
3. Al recuperar la conexión, la cola envía la operación con **la misma
   identidad**; un reintento no crea una segunda venta (verificado en
   PostgreSQL real: `IDEMPOTENCY_PAYLOAD_MISMATCH` si el contenido cambió).
4. Si el servidor **rechaza definitivamente** (por ejemplo, el stock ya no
   existe), la cola marca `requires_action`: la venta offline **se conserva**.

Motivo: la venta ya se cobró con el cliente delante y la mercancía pudo
entregarse. Descartarla en silencio ocultaría dinero cobrado y mercancía fuera.
Esta política se mantiene sin cambios hasta que se autorice lo contrario.

---

## 3. Inventario offline: lo que sí y lo que no puede garantizar

| Pregunta | Respuesta verificada |
| --- | --- |
| ¿Se descuentan existencias al vender offline? | No en el servidor: el descuento ocurre al sincronizar, dentro de la transacción de la venta |
| ¿Se evita vender más que el stock local? | La UI marca «Sin stock» con el stock conocido (`stock <= 0`) y muestra el disponible; no existe una reserva local por terminal en el cliente |
| ¿Qué pasa si dos terminales venden offline la última unidad? | Ambas pueden permitirlo (no se coordinan entre sí). Al sincronizar, la **condición atómica** `UPDATE … WHERE quantity + delta >= 0` deja pasar **solo a una**; la otra recibe `INSUFFICIENT_WAREHOUSE_STOCK`. Probado con PostgreSQL real: 1 venta, 1 movimiento, stock 0, nunca negativo |
| ¿Qué pasa si otra terminal consume el stock mientras este equipo está offline? | Igual: la que sincroniza después recibe el rechazo definitivo y su venta queda `requires_action` |
| ¿Se permite stock negativo? | No. La sentencia condicional lo impide en la base |
| ¿Se conserva el dinero recibido? | Sí, como registro local del cobro offline; el sistema **no** puede deducir si el cajero ya entregó el efectivo |
| ¿Se mantiene la sesión de caja original? | Sí, viaja en el payload y el backend valida pertenencia y ventana del turno |
| ¿Se recuperan las ventas tras un reinicio? | Sí: SQLite persistente + cola durable; probado en suites de durabilidad |
| ¿La sincronización es automática? | Sí: al iniciar, al volver a primer plano (`AppLifecycleState.resumed` → `processPending`), por temporizador y al recuperar conectividad; con backoff y single-flight |

---

## 4. Errores recuperables vs. conflictos humanos

| Situación | Tratamiento actual |
| --- | --- |
| Sin red, timeout, 5xx | Reintento automático con backoff |
| Token vencido | `auth_blocked`: pide iniciar sesión, no pierde la operación |
| `INSUFFICIENT_WAREHOUSE_STOCK` en una venta ya cobrada offline | `requires_action`: revisión humana (no se descarta) |
| `ORIGIN_SESSION_CLOSED`, `ORIGIN_SESSION_NOT_FOUND`, `LEGACY_MISSING_SESSION` | `requires_action`: el turno ya no admite la operación |
| `PRODUCT_HAS_HISTORY` | Decisión explícita del encargado |
| Venta ya registrada (misma identidad) | Se confirma y se retira el pendiente |

---

## 5. Comparación detallada de las tres alternativas

### A. Mantener el estado actual y permitir corregir desde el ticket

**Funcionamiento.** La venta offline rechazada se conserva en su tabla, con su
`clientRequestId` original y el motivo del rechazo. El cajero ve la venta en un
estado «no registrada» y puede corregirla (cantidad, producto, almacén) y
reenviarla con una **identidad nueva**. La original queda como evidencia
histórica, marcada como rechazada, sin volver a intentarse.

| Dimensión | Valoración |
| --- | --- |
| Ventajas | No oculta dinero ni mercancía; conserva trazabilidad completa; no cambia la política de seguridad; reversible |
| Desventajas | El cajero debe actuar una vez por conflicto; requiere una pantalla de corrección |
| Riesgo financiero | Bajo: el cobro sigue registrado localmente y el rechazo está explicado |
| Riesgo de inventario | Bajo: no se inventa stock; la corrección se valida de nuevo contra el servidor |
| Impacto multiempresa | Ninguno: la corrección mantiene empresa, usuario y turno originales |
| Impacto en clientes actuales | Ninguno hasta que se publique la pantalla; las ventas pendientes siguen igual |
| Complejidad | Media (una pantalla + un comando de reenvío con identidad nueva) |
| Compatibilidad | Alta: usa la cola, el almacén local y el backend sin cambios de contrato |

### B. Anular automáticamente la venta offline y restaurar el stock local

**Funcionamiento.** Ante un rechazo definitivo de una venta ya cobrada offline,
el cliente la marca como anulada, restaura el stock local y avisa al cajero.

| Dimensión | Valoración |
| --- | --- |
| Ventajas | Cero intervención; no quedan pendientes |
| Desventajas | Borra de la vista una venta que pudo entregarse; el arqueo de caja deja de cuadrar con lo cobrado |
| Riesgo financiero | **Alto**: si el cajero recibió efectivo y entregó mercancía, el sistema pierde el rastro del cobro |
| Riesgo de inventario | **Alto**: el stock local se restaura, pero la mercancía puede no estar físicamente en el almacén |
| Impacto multiempresa | Ninguno técnico, pero agrava descuadres por empresa |
| Impacto en clientes actuales | Muy alto: cambia el significado de una venta ya cerrada |
| Complejidad | Baja-media |
| Compatibilidad | Media: requiere un estado nuevo y reglas de arqueo |

**No recomendada.** Solo sería aceptable si el cobro offline no hubiera podido
completarse nunca, y hoy el sistema no puede saberlo.

### C. Reserva local de stock por terminal

**Funcionamiento.** Cada dispositivo mantiene un libro local de existencias que
se descuenta al vender offline y se reconcilia al sincronizar.

| Dimensión | Valoración |
| --- | --- |
| Ventajas | Evita sobreventa dentro del mismo equipo; el cajero ve disponibilidad realista |
| Desventajas | **No coordina terminales distintas** sin servidor; dos equipos offline siguen pudiendo vender la última unidad; añade una segunda verdad de inventario |
| Riesgo financiero | Bajo |
| Riesgo de inventario | Medio: un libro local desincronizado puede bloquear ventas válidas o permitir otras inválidas |
| Impacto multiempresa | Ninguno si el libro se aísla por empresa y almacén |
| Impacto en clientes actuales | Medio: requiere migración de la base local y recalcular existencias |
| Complejidad | Alta (ledger nuevo, reconciliación, migraciones locales, pruebas por plataforma) |
| Compatibilidad | Media: encaja con el `warehouseStock` del servidor, pero duplica su lógica |

**Recomendación:** **A** ahora mismo. C solo si se demuestra sobreventa repetida
entre terminales offline en producción. B no se recomienda.

---

## 6. Lo que no se ha verificado en esta auditoría

- Ejecución real en Android/iOS con pérdida de red (sin dispositivos).
- Comportamiento con 10+ pendientes simultáneos en un dispositivo real.
- Coordinación entre terminales offline: probada a nivel de **servidor**
  (condición atómica), no con varios dispositivos físicos.
