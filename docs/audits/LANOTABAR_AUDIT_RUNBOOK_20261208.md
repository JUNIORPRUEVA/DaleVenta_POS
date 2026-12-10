# Runbook: auditoría de solo lectura de LANOTABAR (RD$2,033)

**Fecha:** 2026-12-08
**Estado:** preparado y validado contra el esquema real; **no ejecutado** contra
producción porque esta sesión no tiene credenciales de la base.

---

## 0. Por qué no se ha ejecutado aquí

No hay acceso autorizado a la base de producción en esta sesión. El script se
validó contra un PostgreSQL 17.9 aislado con las migraciones del repositorio:
todas sus consultas se ejecutan sin error. Lo que falta es la credencial de
lectura.

---

## 1. Preparación (una sola vez)

1. Crear, si es posible, un usuario de base **solo lectura** para esta auditoría:

   ```sql
   CREATE ROLE fullpos_audit LOGIN PASSWORD '<secreto>' NOSUPERUSER NOCREATEDB NOCREATEROLE;
   GRANT CONNECT ON DATABASE <base> TO fullpos_audit;
   GRANT USAGE ON SCHEMA public TO fullpos_audit;
   GRANT SELECT ON ALL TABLES IN SCHEMA public TO fullpos_audit;
   ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO fullpos_audit;
   ```

   Si no se puede crear, usar el usuario existente y confiar en el modo de solo
   lectura del paso 3.

2. Copiar el script al servidor o ejecutarlo desde el repositorio:

   `apps/api/scripts/audit/lanotabar-readonly.ts`

3. **Nunca** escribir la URL con contraseña en un chat, un ticket o un informe.
   Pasarla por variable de entorno en la propia máquina.

---

## 2. Ejecución

Desde `apps/api`:

```powershell
$env:DATABASE_URL = 'postgresql://fullpos_audit:<secreto>@<host>:5432/<base>'
npx ts-node --transpile-only -P tsconfig.scripts.json `
  scripts/audit/lanotabar-readonly.ts `
  --slug lanotabar --amount 2033 --days 14 `
  --product "presidente mediana dura"
```

Opcional, si se copió la «Referencia» que muestra la app:

```powershell
  --request-id <clientRequestId>
```

El script imprime un JSON. Guardarlo (sin credenciales) como evidencia.

### Garantías del script

- No contiene `create`, `update`, `delete`, `upsert` ni `$executeRaw`.
- Todas las consultas filtran por empresa.
- Están acotadas (`take 200`; barrido de 5.000 movimientos) e informan si
  truncaron.
- Si la empresa no existe, termina sin consultar nada más.

---

## 3. Lectura del resultado

| Campo | Interpretación |
| --- | --- |
| `company: null` | El `slug` no existe: confirmar el identificador real de la empresa antes de concluir nada |
| `salesMatchingAmount` | Si hay una venta de ~RD$2,033 en la ventana, revisar `paymentMethod`, `status`, `isDeleted`, `cancelledAt` y `clientRequestId` |
| `itemsOfThoseSales` | Confirma si la partida es «presidente mediana dura» |
| `fiscalDocumentsOfThoseSales` | Documentos e-CF asociados a esas ventas |
| `cashMovementsMatchingAmount` | Movimiento de caja por el importe |
| `requestIdLookup` | Resultado exacto para el `clientRequestId`: venta y movimiento |
| `productsMatchingName` / `warehouseStockOfThoseProducts` | Existencias actuales por almacén |
| `inventoryMovementsOfThoseProducts` | Movimientos de inventario del producto en la ventana |
| `systemic.companiesWithCashMovementsWithoutSale` | Otras empresas con movimientos de caja sin venta: posible alcance del mismo comportamiento |

### Interpretación correcta (importante)

- **Sin venta y sin movimiento** → el servidor no registró nada. Es coherente
  con un rechazo antes de escribir. **No** demuestra que el cajero no recibiera
  efectivo: eso solo se sabe mirando la caja física.
- **Venta encontrada** → el rechazo del cliente y el registro del servidor no
  coinciden: incidente distinto, escalar con el `saleId`.
- **Movimiento de caja sin venta** → caso de conciliación: el servidor vio la
  petición llegar a caja pero no hay venta. Es exactamente el estado que la app
  mostraba como «no concluyente»; requiere decisión humana.

---

## 4. Evidencia a conservar

1. JSON completo de salida (sin credenciales).
2. Fecha y hora de la ejecución.
3. Versión del script (commit `80881709d` o posterior).
4. Captura de la pantalla del incidente en la app, con la «Referencia» visible.
