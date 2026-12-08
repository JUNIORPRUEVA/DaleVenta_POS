$ErrorActionPreference = 'Stop'
$pg = 'C:\Program Files\PostgreSQL\17\bin\psql.exe'
$base = 'http://127.0.0.1:3010'
$login = Invoke-RestMethod -Uri "$base/auth/login" -Method Post -ContentType 'application/json' -Body (@{identifier='uat.admin@daleventa.local';password='LocalUat!2026'} | ConvertTo-Json)
$headers = @{ Authorization = "Bearer $($login.accessToken)"; 'x-client-device-id' = 'e2e-device-001'; 'x-client-platform' = 'windows' }
$session='55555555-5555-4555-8555-555555555555'; $terminal='24508207-2e95-4c9e-a80b-6b485727a280'; $warehouse='6907dd45-d0fe-40a5-8b9d-034e565abc76'; $product='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'
$rid = "e2e-stock-$([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())"
Write-Output "REQUEST_ID=$rid"
$sqlFile = Join-Path $PWD 'stock-setup.sql'
@"
UPDATE warehouse_stocks SET quantity = 0 WHERE product_id = '$product';
UPDATE "Product" SET stock = 0 WHERE id = '$product';
"@ | Set-Content $sqlFile -Encoding UTF8
& $pg -h 127.0.0.1 -p 55500 -U ci -d daleventa_uat_local -q -f $sqlFile | Out-Null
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
