$ErrorActionPreference = 'Stop'
$base = 'http://127.0.0.1:3010'
if ($env:APP_ENV -ne 'uat' -or $env:UAT_LOCAL_ONLY -ne 'true') {
  throw 'Este ensayo solo puede ejecutarse con APP_ENV=uat y UAT_LOCAL_ONLY=true.'
}
if ([string]::IsNullOrWhiteSpace($env:FULLPOS_LOCAL_HTTP_PASSWORD)) {
  throw 'Configura la credencial de la cuenta ficticia en FULLPOS_LOCAL_HTTP_PASSWORD; no la escribas en el repositorio.'
}
$login = Invoke-RestMethod -Uri "$base/auth/login" -Method Post -ContentType 'application/json' -Body (@{identifier='uat.admin@daleventa.local';password=$env:FULLPOS_LOCAL_HTTP_PASSWORD} | ConvertTo-Json)
$token = $login.accessToken
$headers = @{ Authorization = "Bearer $token"; 'x-client-device-id' = 'e2e-device-001'; 'x-client-platform' = 'windows' }
$session = '55555555-5555-4555-8555-555555555555'
$terminal = '24508207-2e95-4c9e-a80b-6b485727a280'
$warehouse = '6907dd45-d0fe-40a5-8b9d-034e565abc76'
$product = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaa1'
$requestId = "e2e-http-$([DateTimeOffset]::UtcNow.ToUnixTimeMilliseconds())"
function SaleBody([string]$rid, [double]$qty) {
  @{
    clientRequestId = $rid
    originCashSessionId = $session
    originTerminalId = $terminal
    terminalId = $terminal
    warehouseId = $warehouse
    saleOccurredAt = (Get-Date).ToUniversalTime().ToString('o')
    fiscalVoucherType = 'NORMAL'
    paymentMethod = 'cash'
    items = @(@{ productId = $product; qty = $qty; priceSoldUnit = 100; costUnitSnapshot = 50 })
  } | ConvertTo-Json -Depth 6
}
Write-Output "REQUEST_ID=$requestId"
$first = Invoke-RestMethod -Uri "$base/sales" -Method Post -Headers $headers -ContentType 'application/json' -Body (SaleBody $requestId 1)
$replay = Invoke-RestMethod -Uri "$base/sales" -Method Post -Headers $headers -ContentType 'application/json' -Body (SaleBody $requestId 1)
Write-Output "FIRST_ID=$($first.id)"
Write-Output "REPLAY_ID=$($replay.id)"
Write-Output "IDEMPOTENT=$($first.id -eq $replay.id)"
$mismatch = $false
try { Invoke-RestMethod -Uri "$base/sales" -Method Post -Headers $headers -ContentType 'application/json' -Body (SaleBody $requestId 2) | Out-Null } catch { $mismatch = $true; Write-Output "MISMATCH_HTTP=$([int]$_.Exception.Response.StatusCode)"; try { $r = $_.ErrorDetails.Message | ConvertFrom-Json; Write-Output "MISMATCH_CODE=$($r.code)" } catch {} }
Write-Output "MISMATCH_BLOCKED=$mismatch"
