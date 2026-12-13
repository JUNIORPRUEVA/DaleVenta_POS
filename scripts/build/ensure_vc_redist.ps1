param(
  [string]$RedistPath = (Join-Path $PSScriptRoot '..\..\installer\redist\VC_redist.x64.exe'),
  [switch]$VerifyOnly
)

$ErrorActionPreference = 'Stop'
# ISCC puede heredar PSModulePath de PowerShell 7 al invocar Windows PowerShell.
# Cargar los modulos del host evita resolver una version de otra edicion.
Import-Module (Join-Path $PSHOME 'Modules\Microsoft.PowerShell.Security\Microsoft.PowerShell.Security.psd1') -ErrorAction Stop
Import-Module (Join-Path $PSHOME 'Modules\Microsoft.PowerShell.Utility\Microsoft.PowerShell.Utility.psd1') -ErrorAction Stop
$RedistPath = [IO.Path]::GetFullPath($RedistPath)

function Assert-Redist {
  param([string]$Path)
  $file = Get-Item -LiteralPath $Path -ErrorAction Stop
  if ($file.Length -lt 10MB) { throw 'Visual C++ x64: archivo incompleto.' }
  $signature = Get-AuthenticodeSignature -LiteralPath $Path
  if ($signature.Status -ne 'Valid' -or
      $signature.SignerCertificate.Subject -notmatch '(^|,\s*)O=Microsoft Corporation(,|$)') {
    throw 'Visual C++ x64: se exige una firma valida de Microsoft Corporation.'
  }
  if ($file.VersionInfo.ProductName -notmatch '^Microsoft Visual C\+\+ .*Redistributable \(x64\)' -or
      $file.VersionInfo.FileMajorPart -lt 14) {
    throw 'Visual C++ x64: el archivo firmado no es el redistribuible v14 x64.'
  }
  Write-Output "Visual C++ x64 verificado: $($file.VersionInfo.FileVersion) SHA256=$((Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash)"
}

if (Test-Path -LiteralPath $RedistPath) {
  Assert-Redist -Path $RedistPath
  return
}
if ($VerifyOnly) { throw 'Falta installer/redist/VC_redist.x64.exe. Ejecute scripts/build/ensure_vc_redist.ps1.' }

$directory = Split-Path -Parent $RedistPath
New-Item -ItemType Directory -Path $directory -Force | Out-Null
$temporary = Join-Path $directory ('vc-redist-' + [Guid]::NewGuid().ToString('N') + '.exe')
try {
  Invoke-WebRequest -Uri 'https://aka.ms/vc14/vc_redist.x64.exe' -OutFile $temporary -UseBasicParsing -TimeoutSec 120
  Assert-Redist -Path $temporary
  Move-Item -LiteralPath $temporary -Destination $RedistPath -ErrorAction Stop
} finally {
  if (Test-Path -LiteralPath $temporary) { Remove-Item -LiteralPath $temporary -Force }
}
