$ErrorActionPreference = 'Stop'
$pg = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
$base = 'http://127.0.0.1:3010'
if ($env:APP_ENV -ne 'uat' -or $env:UAT_LOCAL_ONLY -ne 'true') {
  throw 'Este ensayo solo puede ejecutarse con APP_ENV=uat y UAT_LOCAL_ONLY=true.'
}
if ([string]::IsNullOrWhiteSpace($env:FULLPOS_LOCAL_HTTP_PASSWORD)) {
  throw 'Configura la credencial de la cuenta ficticia en FULLPOS_LOCAL_HTTP_PASSWORD; no la escribas en el repositorio.'
}
$login = Invoke-RestMethod -Uri "$base/auth/login" -Method Post -ContentType 'application/json' -Body (@{identifier='uat.admin@daleventa.local';password=$env:FULLPOS_LOCAL_HTTP_PASSWORD} | ConvertTo-Json)
$headers = @{ Authorization = "Bearer $($login.accessToken)"; 'x-client-device-id' = 'e2e-device-001'; 'x-client-platform' = 'windows' }
$session='55555555-5555-4555-8555-555555555555'; $terminal='24508207-2e95-4c9e-a80b-6b485727a280'; $warehouse='6907dd45-d0fe-40a5-8b9d-034e565abc76'; $product='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'
$rid = "e2e-stock-$([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())"
Write-Output "REQUEST_ID=$rid"
$sqlFile = Join-Path $PWD 'stock-setup.sql'
@"
\set ON_ERROR_STOP on
BEGIN;
DO `$`$ BEGIN
  IF current_database() <> 'daleventa_uat_local' THEN
    RAISE EXCEPTION 'Disposable local fixture database required';
  END IF;
END `$`$;
UPDATE warehouse_stocks SET quantity = 0 WHERE product_id = '$product'
  AND company_id = (SELECT id FROM companies WHERE slug = 'uat-uom-enabled');
UPDATE "Product" SET stock = 0 WHERE id = '$product'
  AND company_id = (SELECT id FROM companies WHERE slug = 'uat-uom-enabled');
COMMIT;
"@ | Set-Content $sqlFile -Encoding UTF8
& $pg -h 127.0.0.1 -p 55500 -U ci -d daleventa_uat_local -q -f $sqlFile | Out-Null
if ($LASTEXITCODE -ne 0) { throw 'No se modificó el stock: falló la preparación aislada.' }
$code = $null; $status = $null
try {
  Invoke-RestMethod -Uri "$base/sales" -Method Post -Headers $headers -ContentType 'application/json' -Body (@{
    clientRequestId=$rid; originCashSessionId=$session; originTerminalId=$terminal; terminalId=$terminal; warehouseId=$warehouse;
    saleOccurredAt=(Get-Date).ToUniversalTime().ToString('o'); fiscalVoucherType='NORMAL'; paymentMethod='cash';
    items=@(@{productId=$product; qty=1; priceSoldUnit=100; costUnitSnapshot=50})
  } | ConvertTo-Json -Depth 6) | Out-Null
} catch {
  $status = [int]$_.Exception.Response.StatusCode
  try { $code = ($_.ErrorDetails.Message | ConvertFrom-Json).code } catch {}
}
Write-Output "HTTP=$status CODE=$code"
& $pg -h 127.0.0.1 -p 55500 -U ci -d daleventa_uat_local -tA -v rid=$rid -v product=$product -f (Join-Path $PWD 'stock-assertions.sql')
