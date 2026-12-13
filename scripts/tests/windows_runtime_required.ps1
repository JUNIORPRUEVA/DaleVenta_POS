param(
  [Parameter(Mandatory = $true)][string]$MicrosoftRedist,
  [Parameter(Mandatory = $true)][string]$IsccPath
)
$ErrorActionPreference = 'Stop'
$root = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..'))
$fixture = Join-Path $root ('.uat\runtime-guard-' + [Guid]::NewGuid().ToString('N'))
$installer = Join-Path $fixture 'installer'
$scripts = Join-Path $fixture 'scripts\build'
$redist = Join-Path $installer 'redist\VC_redist.x64.exe'
New-Item -ItemType Directory -Force -Path $installer,$scripts,(Split-Path $redist -Parent) | Out-Null
Copy-Item -LiteralPath (Join-Path $root 'installer\setup.iss') -Destination $installer
Copy-Item -LiteralPath (Join-Path $root 'scripts\build\ensure_vc_redist.ps1') -Destination $scripts
$validator = Join-Path $scripts 'ensure_vc_redist.ps1'

foreach ($relative in @('scripts\build\ensure_vc_redist.ps1','scripts\build\build_windows_release.ps1','installer\find_and_build_inno.ps1')) {
  $tokens = $null; $errors = $null
  [void][Management.Automation.Language.Parser]::ParseFile((Join-Path $root $relative),[ref]$tokens,[ref]$errors)
  if ($errors.Count) { throw "PowerShell parse failed: $relative" }
}

function Invoke-Compiler {
  param([string]$Name)
  $result = & $IsccPath (Join-Path $installer 'setup.iss') "/O$fixture\output" "/DMyAppSourceDir=$fixture\payload" '/DMyAppUat=1' '/DMyAppUatName=TEST ONLY - DO NOT INSTALL' 2>&1
  $code = $LASTEXITCODE
  $result | Out-File -LiteralPath (Join-Path $fixture "$Name.log") -Encoding utf8
  return [pscustomobject]@{Code=$code;Text=($result -join "`n")}
}

$missing = Invoke-Compiler -Name 'missing'
if ($missing.Code -eq 0 -or $missing.Text -notmatch 'Falta redist') { throw 'Missing-runtime compilation was not blocked by the intended guard.' }
Write-Output 'PASS: raw Inno compilation rejects missing runtime.'

Copy-Item -LiteralPath $MicrosoftRedist -Destination $redist
$stream = [IO.File]::Open($redist,[IO.FileMode]::Open,[IO.FileAccess]::ReadWrite)
try {
  $stream.Position=4096; $value=$stream.ReadByte()
  $stream.Position=4096; $stream.WriteByte([byte]($value -bxor 1))
} finally { $stream.Dispose() }
$invalid = Invoke-Compiler -Name 'tampered'
if ($invalid.Code -eq 0 -or $invalid.Text -notmatch 'validacion de firma') { throw 'Tampered-runtime compilation was not blocked by signature validation.' }
Write-Output 'PASS: raw Inno compilation rejects tampered Microsoft runtime.'

Copy-Item -LiteralPath $MicrosoftRedist -Destination $redist -Force
& $validator -VerifyOnly -RedistPath $redist
$payload = Join-Path $fixture 'payload'
$icon = Join-Path $fixture 'apps\fulltech_app\windows\runner\resources\app_icon.ico'
New-Item -ItemType Directory -Force -Path "$payload\updater",(Split-Path $icon -Parent) | Out-Null
Copy-Item -LiteralPath (Join-Path $root 'apps\fulltech_app\windows\runner\resources\app_icon.ico') -Destination $icon
Set-Content -LiteralPath "$payload\fullpos_cloud.exe" -Value 'SYNTHETIC FIXTURE - NEVER EXECUTE' -Encoding ASCII
Set-Content -LiteralPath "$payload\updater\FullposUpdater.exe" -Value 'SYNTHETIC FIXTURE - NEVER EXECUTE' -Encoding ASCII
$valid = Invoke-Compiler -Name 'valid'
if ($valid.Code -ne 0 -or $valid.Text -notmatch 'VC_redist.x64.exe' -or
    -not (Test-Path -LiteralPath "$fixture\output\FullPOS-UAT-Setup-0.0.0-0.exe")) {
  throw "Valid-runtime fixture did not compile or embed VC_redist. Evidence: $fixture"
}
Write-Output 'PASS: valid signed x64 runtime is embedded in a synthetic UAT installer.'
Write-Output 'No installer was executed. No clean-PC installation acceptance is claimed.'
Write-Output "Evidence: $fixture"
