# Auditoría ampliada: descuentos por artículo y cambios de cantidad

Fecha: 11/12/2026. Worktree `C:/t/fp-ticket-empty-hotfix-20261211`, rama
`agent/ticket-vacio-hotfix-20261211`. Candidato local con las correcciones
anteriores aún sin publicar. **NO-GO para publicar este candidato.**

## Alcance y seguridad

Auditoría del código real y ejecución de pruebas adicionales temporales,
ignoradas por Git. No se cambió lógica de negocio en esta fase. Se conservaron
los 20 archivos modificados y el informe previo que ya existían al comenzar.
PostgreSQL exclusivo de pruebas: `fullpos_ecf_ephemeral_test`, loopback 56711,
contenedor propio con tmpfs. Empresas, usuarios y productos ficticios. Sin
acceso nuevo a producción, credenciales reales, emisiones, cobros, despliegues
ni modificaciones de bases compartidas.

## Resultados confirmados

### 1. Cambiar la cantidad sustituye un descuento manual (ALTO)

**HECHO:** dos pruebas widget sobre la pantalla real de Facturación reproducen:
precio original 100, descuento manual 30, precio final elegido 70. Al pasar a
dos unidades, el recálculo mayorista devuelve 80 y la pantalla queda en 160 en
lugar de conservar la decisión manual (140). Ocurre tanto al editar cantidad y
descuento juntos como al incrementar cantidad después de descontar.

Fuente: `cotizaciones_screen.dart:5344` aplica el descuento; `:5380` vuelve a
invocar `_repriceCartForWholesale`; `:5239` sustituye `unitPrice` y
`originalUnitPrice` con la resolución de la lista. No existe un descuento manual
separado que esa operación pueda conservar. Las respuestas de lista de las
pruebas son controladas, no consultas a un proveedor/cliente real.

También hay un límite contractual de backend: `PriceListsService` compara el
precio recibido con el resuelto por la lista y rechaza diferencias. No basta
con conservar el precio en Flutter: la combinación lista + descuento manual
debe tener un contrato explícito y autorizado. Esta segunda parte se confirmó
por lectura del código, no mediante una emisión externa.

### 2. La fila conserva el total antiguo después de editar el descuento (ALTO)

**HECHO:** tras el recálculo mayorista, dos unidades a 80 congelan un subtotal
de fila de 160. Cambiar sólo el descuento a 30 deja el precio unitario en 70 y
el pie en 140, pero la fila continúa mostrando 160. La prueba widget verifica
la presencia simultánea de 70, 160 y 140; falla la expectativa de que 160 deje
de mostrarse. No se afirma que el total del pie siga siendo 160.

Fuente: `CotizacionItem.total` usa preferentemente `lineTotalSnapshot`.
`copyWith` conserva ese snapshot cuando se cambia `unitPrice` o `qty` sin
sustituirlo. `_openLineEditor` no lo invalida. Deben revisarse también los
snapshots derivados de costo/utilidad al modificar la cantidad.

### 3. Venta sin ITBIS: descuento general mal aplicado en compatibilidad (ALTO)

**HECHO en PostgreSQL real local:** dos unidades a 90, precio original 100 y
descuento general 5:

- Cliente que envía `expectedTotalSold=175`: total guardado 175, pero el backend
  cambia el precio de venta por unidad a 87.50. El snapshot comercial conserva
  bruto 200 y descuento por artículos 20. El descuento general queda incorporado
  al precio además de figurar en el descuento del documento.
- Petición compatible sin `expectedTotalSold`: guarda **185**, aunque el neto
  exento es **175** y el descuento total declarado es 25. No es una venta real.

Fuente: `sales.service.ts:1943` inicia el total sin ITBIS con el descuento
positivo y luego agrega subtotales. La rama `:1958` corrige mediante el total
recibido y redistribuye precios, ocultando el primer desacuerdo en clientes
nuevos. Debe calcularse desde las mismas líneas netas autoritativas, sin depender
del total enviado para corregirlo. No se debe quitar la validación del cliente.

### 4. Cantidades de tres decimales: contrato local incompatible (ALTO)

**HECHO:** la aplicación/API permiten una unidad KG con precisión 3. La venta
fiscal de cantidad **1.234** pasa el cálculo, pero la preparación local falla
con `ECF_EMISSION_CONTRACT_BLOCKED`. La evidencia del mapeador identifica
`/itemDetails/0/quantityItem`, restricción `multipleOf`. Se reproduce con ITBIS
incluido/adicional y con/sin descuento general.

No quedan ventas ni documentos comprometidos en esas pruebas. La cantidad de
0.5 sí pasa. Es una incompatibilidad entre la unidad configurada y el contrato
local de preparación, no prueba de rechazo de DGII ni de que el proveedor
vigente admita tres decimales. Antes de cambiar una restricción, contrastar el
contrato vigente; si exige dos decimales, avisar antes de cobrar y nunca redondear
silenciosamente una cantidad real.

### 5. ITBIS adicional de muchas partidas pequeñas: redondeo incompleto (ALTO)

**HECHO sobre el candidato local:** seis líneas de 0.03 con ITBIS adicional
producen comercialmente base 0.18, ITBIS por línea acumulado 0.06 y total 0.24.
El núcleo fiscal alineado por tasa espera ITBIS 0.03 y total 0.21. La preparación
lanza `ECF_TOTAL_ITBIS_MISMATCH` y `ECF_TOTAL_AMOUNT_MISMATCH`; la venta se revierte.

La corrección anterior cubría el caso real de ITBIS incluido de 22000, pero al
extender la matriz queda pendiente alinear TAMBIÉN el cálculo comercial de
ITBIS adicional con el mismo criterio. No debe publicarse el cambio parcial ni
ampliar tolerancias. Este caso lanza un `Error` genérico de validación fiscal:
debe convertirse de forma controlada en rechazo local definitivo, exclusivamente
dentro de la transacción de venta. El comportamiento HTTP completo de este nuevo
caso no se ejecutó; que pudiera quedar como incierto es un riesgo de integración,
no un cobro externo observado.

### 6. Porcentaje por artículo y precio con más de dos decimales (MEDIO)

**HECHO:** precio original 0.99, descuento 5%, cantidad 100: el editor puede
producir 0.9405 por unidad y total 94.05. PostgreSQL persiste `priceSoldUnit` con
dos decimales, **0.94**, manteniendo el total **94.05**. Cien por 0.94 son 94.00.
Se reproduce con ITBIS incluido, adicional y desactivado. El total cargado sigue
el cálculo del servidor, pero el precio redondeado no lo reproduce al multiplicar.

Fuente: `_openLineEditor` calcula el precio porcentual sin cuantizarlo;
`SaleItem.priceSoldUnit` y `originalUnitPriceSnapshot` son Decimal(12,2).
Definir una representación coherente del descuento y mostrarla sin inventar
ajustes ni alterar documentos históricos. Esta auditoría no autoriza aumentar
la escala de columnas productivas.

### 7. Aumentar un precio conservando un original inferior (MEDIO)

**HECHO en PostgreSQL local:** precio original 100, nuevo precio 120, cantidad
2: la venta fiscal se prepara por 240 sin descuento, pero el bruto comercial
guardado sigue en 200. `buildSalePdfViewData` usa ese bruto para el subtotal.
El estado es admitido por el DTO; `_nextOriginalUnitPrice`/la edición manual
pueden conservar una referencia anterior. La prueba cubre el contrato de venta;
no se afirma haber completado esa edición concreta desde UI de producción.

Normalizar coherentemente la referencia original cuando no hay descuento,
sin fabricar un descuento negativo ni corregir históricos automáticamente.

## Evidencia y pruebas ejecutadas

Harnesses temporales `.uat/create_discount_quantity_audit.py` y
`.uat/create_wholesale_quantity_audit.py`: cargan/copían el código y fixtures
actuales, añaden casos de auditoría sin modificar archivos de negocio.

```text
python .uat/create_discount_quantity_audit.py
python .uat/discount_quantity_pg_check.py
81 pruebas: 66 PASS / 15 FAIL (fallos esperados por los hallazgos, no ocultados).
```

El conjunto incluye los controles fiscales/atómicos existentes y 36 casos
adicionales. Quince expectativas fallidas corresponden a cinco variantes sin
ITBIS/descuento general, una variante antigua sin total esperado, cuatro
variantes de cantidad 1.234, tres de precio porcentual con decimales, una de
incremento de precio y una de ITBIS adicional pequeño.

```text
python ../../.uat/create_wholesale_quantity_audit.py
flutter test --no-pub .uat/wholesale_quantity_audit_test.dart --plain-name AUDIT --concurrency=1 --reporter expanded
3 pruebas widget FAIL: dos de sustitución del descuento y una de subtotal de fila obsoleto.
```

Evidencias ignoradas por Git:
- `.uat-discount-quantity-audit.log`
- `.uat/discount-quantity-observations.json`
- `.uat-wholesale-quantity-audit.log`

Los primeros ensayos detectaron errores del harness (destino del JSON aún sin
crear y configuración ficticia que no habilitaba la venta normal). Se corrigió
sólo el harness para representar los escenarios permitidos. Los números
anteriores corresponden a la última corrida, con esos errores eliminados.

## Qué funciona en la matriz

Se conservan los controles de aislamiento, idempotencia y rollback. Las ventas
directas probadas con cantidades 1, 2, 5 y 0.5, descuento por artículo de 10 y
descuento general 0/5, con ITBIS incluido/adicional, pasan salvo las limitaciones
detalladas. Los fallos fiscales probados no dejan una venta comprometida y no
hubo llamadas externas. No se deben presentar esos PASS como prueba de todos
los descuentos posibles, del canal productivo o de aceptación DGII.

## Plan de corrección antes del PR final

1. Unificar importes y reparto fiscal para ITBIS incluido/adicional/exento y
   venta normal sin ITBIS. El total esperado verifica, no reescribe precios.
2. Separar precio de lista y descuento manual, preservarlo al cambiar cantidad
   y coordinar el contrato de backend con sus permisos. Invalidar los snapshots
   derivados de la fila cuando se cambia cantidad/precio/descuento.
3. Acordar una representación monetaria exacta de porcentajes y referencias
   originales, compatible con persistencia, PDF y ticket. No migrar por defecto.
4. Validar precisión de unidad contra el contrato fiscal ANTES de registrar el
   intento; devolver rechazos tipados para preparación revertida. Nunca liberar
   automáticamente resultados de envío inciertos o ventas confirmadas.
5. Convertir estas reproducciones en pruebas permanentes mínimas, ampliar
   combinaciones de descuentos/listas/cantidad y repetir regresión integrada.

Se detiene en AUDIT/PLAN conforme a AGENTS.md §6 para esta ampliación financiera.
Las correcciones anteriores permanecen conservadas; no se añadió push, commit,
merge, migración productiva, publicación ni despliegue en esta auditoría.

**Estado: NO-GO. Los hallazgos nuevos deben corregirse y validarse antes de
descargar/publicar una versión para los clientes.**
