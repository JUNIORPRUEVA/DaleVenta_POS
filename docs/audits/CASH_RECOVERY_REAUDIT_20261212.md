# Reauditoría de caja y Centro de recuperación — 2026-12-12

**Actualización posterior:** los tres hallazgos de esta auditoría histórica se
corrigieron y revalidaron localmente. El resultado actualizado y las pruebas
están en `CASH_RECOVERY_CONCURRENCY_FIX_20261212.md`. Se conserva abajo la
evidencia del NO-GO original; no representa el estado posterior a esa corrección.

## Veredicto

**NO-GO para cerrar o publicar esta corrección como resuelta.**
Esta reauditoría encuentra tres defectos reproducibles en el candidato local.
El GO local del informe `CASH_OPENING_AND_BATCH_RECOVERY_20261212.md` queda
superado por estos hallazgos. Las pruebas anteriores eran reales, pero no
cubrían los cruces de concurrencia descritos aquí.

Alcance: lectura del código, contratos, estado, persistencia SQLite y llamadas
de recuperación; ejecución de pruebas existentes y nuevas reproducciones en
artefactos ignorados `.uat`. No se modifica lógica de aplicación, contratos,
datos reales, credenciales ni producción. Se documenta este resultado y se
actualiza solamente el estado de ejecución para impedir un cierre incorrecto.

Worktree: `C:/t/fp-fiscal-wire-20261212`, rama `agent/fiscal-wire-20261212`,
base `7a54a4f01`. Los30 archivos de aplicación/pruebas de la fase anterior
coinciden por SHA256 con `.uat/cash-batch-final-inventory.json`.

## 1. ALTO — una respuesta atrasada reactiva un cobro ya confirmado

**HECHO reproducido.**

Responsables:

- `apps/fulltech_app/lib/core/offline/sale_attempt_reconciliation_providers.dart:104`
- `apps/fulltech_app/lib/core/offline/sale_attempt_reconciliation_providers.dart:126`
- `apps/fulltech_app/lib/core/offline/offline_store.dart:1741`
- `apps/fulltech_app/lib/core/offline/recovery_review_repository.dart`, `_attach`.

Secuencia controlada:

1. El reconciliador consulta un cobro guardado como `requires_action`.
2. Se mantiene aquella respuesta en vuelo, simulando retraso.
3. La publicación de revisión obtiene confirmación del registro existente y
   guarda `review_resolved`. La prueba comprueba que el estado YA está resuelto.
4. Llega la primera respuesta inconclusa, `UNKNOWN`.
5. `recordEvidence` usa el snapshot original y `updatePendingAction` —que llama
   a `putPendingAction`— sin comparar con el estado nuevo de la fila.
6. El estado vuelve a `requires_action` y se sustituyen los metadatos de revisión
   por los de aquel snapshot anterior.

Resultado observado: esperado `review_resolved`, recibido `requires_action`.
Esto reproduce un aviso que reaparece después de haber sido confirmado. El
single-flight del reconciliador no serializa al publicador administrativo;
ambas vías se ejecutan desde el bootstrap y pueden coincidir.

**No se creó otra venta ni se cobró dinero en esta prueba.** El defecto probado
es la regresión del estado local y su aviso. No se afirma que esta sea la causa
original de los90 casos de Sarah y Café sin examinar su equipo.

**RECOMENDACIÓN:** registrar la observación con persistencia condicional/atómica:
una respuesta vieja puede añadir evidencia de lo observado, pero no reactivar
una fila resuelta, sobrescribir evidencia nueva ni recrear una fila eliminada.
La condición debe incluir identidad, propietario y versión/snapshot original.

## 2. ALTO — un vuelo compartido puede devolver el turno de la cuenta anterior

**HECHO reproducido a través de `openSession`.**

Responsables:

- `apps/fulltech_app/lib/modules/cash/cash_repository.dart:96`
- `apps/fulltech_app/lib/modules/cash/cash_repository.dart:613`
- `apps/fulltech_app/lib/modules/cash/cash_repository.dart:617`
- `_withCurrentOwnerGuarded`, `_openSession` y devolución de la sesión recuperada.

Secuencia controlada:

1. Una conciliación de la cuenta sintética A recibe prueba válida de su turno.
2. Se pausa al final del trabajo, en el `refreshStats` que el repositorio espera
   antes de completar. En este punto ya se obtuvo y persistió la evidencia de A.
3. Se cambia la identidad local a otra empresa/usuario sintético B.
4. B pulsa abrir caja usando el mismo repositorio todavía vivo.
5. `_recoverPendingOpenings` encuentra `_openingRecoveryFlight` y espera ese
   futuro sin comprobar a qué propietario pertenece.
6. La comprobación anterior de A falla correctamente al finalizar su guardia,
   pero B recibe el resultado interior del vuelo: el turno de A. Su guardia final
   valida que B sigue siendo B, sin validar que el resultado recibido sea de B.

Resultado observado: `Returned user=opening-user-a; current synthetic
user=opening-user-b`. La prueba exige no devolver un turno ajeno y falla.

El hallazgo es una mezcla de estado local entre cuentas en una ventana de
concurrencia. **No demuestra que el backend permita leer o modificar datos
financieros de otra empresa**: sus consultas autenticadas conservan su ámbito.

**RECOMENDACIÓN:** asociar el vuelo a empresa/usuario originales; no compartir
resultados entre propietarios y revalidar el propietario del resultado antes
de devolverlo al controlador o actualizar su estado. Probar cambio de empresa,
cambio de usuario, cierre de sesión y respuestas tardías en las distintas etapas.

## 3. MEDIO — un turno válido existente todavía genera un pendiente innecesario

**HECHO reproducido; contrato backend verificado por lectura.**

Responsables:

- `apps/api/src/cash/cash.service.ts:248`, `startSession`.
- `apps/api/src/cash/cash.service.ts:275`, devuelve el turno existente.
- `apps/fulltech_app/lib/modules/cash/cash_repository.dart:915`.

Si la pantalla aún muestra caja cerrada y otro dispositivo abrió el turno justo
antes, la primera solicitud de apertura reserva una identidad nueva. El backend
devuelve el turno que YA existe, comportamiento explícito de `startSession`.
El cliente exige que la respuesta tenga la identidad nueva recién reservada;
rechaza el turno existente con `ObsoleteSyncOperationException` y conserva un
nuevo `requires_action`.

La reproducción devuelve exactamente un turno OPEN del usuario correcto y el
importe esperado. Se observa excepción y **un pendiente local nuevo**, aunque la
respuesta contiene un turno vigente. La recuperación agregada puede ayudar en
una comprobación posterior, pero el primer error/aviso innecesario sigue existiendo.
No hace falta una versión antigua de la app: basta una pantalla con estado previo
o la carrera entre equipos.

**RECOMENDACIÓN:** reconciliar explícitamente el resultado «turno ya existente»
con prueba de propietario/identidad/importe reales y conservar su auditoría,
sin relajar la validación de respuestas contradictorias ni borrar incertidumbre
por un simple NOT_FOUND. Evaluar una respuesta aditiva explícita del backend
si hace falta distinguir creación de recuperación de turno existente.

## Verificación del resto del alcance

Se revisaron UI → controlador/repositorio → API → persistencia, las dos vías de
confirmación (reconciliador y publicador), bootstrap, cambios de cuenta, archivo
condicional de aperturas, Retry-After, lotes, cancelación y decisiones manuales.
Se repitieron los siguientes controles existentes:

| Ejecución en esta auditoría | Resultado | Evidencia |
| --- | --- | --- |
| Cinco archivos Flutter: apertura, lote, repositorio, publicador y panel |90 PASS | `.uat/reaudit-existing-regression.log` |
| Cuatro suites backend: apertura, regresión de caja, revisiones y reconciliación de ventas |51 PASS | `.uat/reaudit-backend-regression.log` |
| Tres nuevas reproducciones de aceptación |3 FAIL, repetidos | `.uat/audit-recovery-probes.log`, `audit-recovery-probes-repeat.log`, `audit-recovery-probes-final.log` |
| SHA256 de30 archivos de aplicación/pruebas del candidato | Sin cambios durante la auditoría | `.uat/cash-batch-final-inventory.json` y comprobación por terminal |
| `git diff --check` |PASS | terminal |

Comando de las reproducciones, desde `apps/fulltech_app`:

```powershell
& C:/src/flutter/bin/cache/dart-sdk/bin/dart.exe C:/src/flutter/bin/cache/flutter_tools.snapshot test --no-pub ../../.uat/audit_recovery_probe_test.dart --plain-name 'AUDIT:' --concurrency=1 --reporter expanded
```

Comando backend realmente ejecutado:

```text
npm --workspace apps/api test -- --runTestsByPath src/cash/cash-opening-reconciliation.spec.ts src/cash/cash.recovery-regression.spec.ts src/recovery/recovery-review.service.spec.ts src/sales/sale-attempt-reconciliation.service.spec.ts --runInBand
```

Las reproducciones reutilizan el harness de apertura existente, con SQLite
temporal aislado, identidades ficticias y Dio simulado. Un gate de prueba permite
ordenar las respuestas y el `refreshStats`; no se reemplaza lógica productiva.
El publicador y reconciliador reales se ejecutan contra esa misma SQLite en el
caso1. La variante final del caso2 llama la API pública `openSession` de B.
Son fallos de expectativas funcionales, no errores de compilación o configuración.

Herramientas usadas: terminal, git de lectura/diff, Python para inventario,
Flutter/Dart, Jest y SQLite local. Sin subagentes, servicios externos ni acceso
a cuentas/clientes productivos.

## Criterio para levantar NO-GO

1. Corregir las tres causas en una fase de implementación separada, preservando
   tenant, identidad, importe y auditoría financiera.
2. Convertir las tres reproducciones en regresiones mantenidas, incluyendo una
   prueba de ambos motores concurrentes sobre90 registros.
3. Repetir validación de cuenta/empresa, reinicio, escritura fallida, límites,
   cierre pendiente y turno existente en otro equipo; revisar el delta final.
4. Después preparar publicación coordinada de backend y cliente y aceptación
   controlada en el equipo afectado. No cerrar por monto aproximado los casos
   históricos sin identidad coincidente.

**HIPÓTESIS, no hecho:** cualquiera de estas carreras podría contribuir a avisos
recurrentes, pero los registros reales de Sarah y Café no se inspeccionaron.
No se afirma que su primer incidente tenga una causa determinada ni que los90
pendientes se hayan resuelto. La aplicación no se considera blindada todavía.
