param(
  [switch]$SkipPubGet,
  [switch]$SkipInstaller,
  [switch]$SignArtifacts,
  [switch]$RequireSigning,
  [string]$SignToolPath = $env:FULLPOS_SIGNTOOL_PATH,
  [string]$SigningCertificateThumbprint = $env:FULLPOS_SIGNING_CERT_THUMBPRINT,
  [string]$SigningCertificatePath = $env:FULLPOS_SIGNING_CERT_PATH,
  [string]$SigningCertificatePasswordEnv = $(if ($env:FULLPOS_SIGNING_CERT_PASSWORD_ENV) { $env:FULLPOS_SIGNING_CERT_PASSWORD_ENV } else { 'FULLPOS_SIGNING_CERT_PASSWORD' }),
  [string]$SigningTimestampUrl = $(if ($env:FULLPOS_SIGNING_TIMESTAMP_URL) { $env:FULLPOS_SIGNING_TIMESTAMP_URL } else { 'http://timestamp.digicert.com' }),
  [string]$SigningDigestAlgorithm = $(if ($env:FULLPOS_SIGNING_DIGEST_ALGORITHM) { $env:FULLPOS_SIGNING_DIGEST_ALGORITHM } else { 'sha256' }),
  [string]$ExpectedSignerSubject = $env:FULLPOS_EXPECTED_SIGNER_SUBJECT,
  [string]$ApiBaseUrl = 'https://daleventapos-backend.gcdndd.easypanel.host',
  [string]$AppBaseUrl = 'https://daleventapos-backend.gcdndd.easypanel.host',
  [int]$ApiTimeoutMs = 15000,
  [bool]$GuardianEnabled = $true,
  [bool]$AllowUnsignedUpdatesForProduction = $true,
  [string]$UpdateDownloadAllowedHosts = '612fe68377329d5c3fbc84056a28aa64.r2.cloudflarestorage.com'
)

$ErrorActionPreference = 'Stop'

function Write-Step {
  param([string]$Message)
  Write-Host "[fullpos-build] $Message"
}

function Get-RepoRoot {
  $scriptDir = Split-Path -Parent $PSCommandPath
  return (Resolve-Path -LiteralPath (Join-Path $scriptDir '..\..')).Path
}

function Read-FlutterPubspecVersion {
  param([string]$AppRoot)

  $pubspecPath = Join-Path $AppRoot 'pubspec.yaml'
  $line = Get-Content -LiteralPath $pubspecPath | Where-Object { $_ -match '^\s*version:\s*(\S+)\s*$' } | Select-Object -First 1
  if (-not $line -or $line -notmatch '^\s*version:\s*(\d+\.\d+\.\d+)\+([1-9][0-9]*)\s*$') {
    throw "Invalid Flutter version in $pubspecPath. Expected format x.y.z+build."
  }

  return [pscustomobject]@{
    Version = $Matches[1]
    BuildNumber = [int]$Matches[2]
    VersionInfo = "$($Matches[1]).$($Matches[2])"
    PubspecValue = "$($Matches[1])+$($Matches[2])"
  }
}

function Get-GitCommitSha {
  param([string]$RepoRoot)

  & git -C $RepoRoot rev-parse HEAD
  if ($LASTEXITCODE -ne 0) {
    throw 'Unable to resolve git commit SHA for release metadata.'
  }
}

function Get-InstallerMetadata {
  param(
    [string]$InstallerPath,
    [string]$Version,
    [int]$BuildNumber,
    [string]$CommitSha
  )

  $item = Get-Item -LiteralPath $InstallerPath -ErrorAction Stop
  $hash = Get-FileHash -LiteralPath $InstallerPath -Algorithm SHA256
  $signature = Get-AuthenticodeSignature -LiteralPath $InstallerPath

  return [pscustomobject]@{
    Version = $Version
    BuildNumber = $BuildNumber
    CommitSha = $CommitSha
    Installer = $item.FullName
    SizeBytes = $item.Length
    Sha256 = $hash.Hash
    SignatureStatus = $signature.Status
    SignerSubject = $signature.SignerCertificate.Subject
  }
}

function Find-SignToolPath {
  param([string]$PreferredPath)

  if (-not [string]::IsNullOrWhiteSpace($PreferredPath)) {
    if (Test-Path -LiteralPath $PreferredPath) {
      return (Resolve-Path -LiteralPath $PreferredPath).Path
    }
    throw "Configured signtool.exe was not found: $PreferredPath"
  }

  $command = Get-Command signtool.exe -ErrorAction SilentlyContinue
  if ($command) { return $command.Source }

  $candidates = @(
    'C:\Program Files (x86)\Windows Kits\10\bin',
    'C:\Program Files\Windows Kits\10\bin',
    'C:\Program Files (x86)\Windows Kits\8.1\bin',
    'C:\Program Files\Windows Kits\8.1\bin'
  )
  foreach ($root in $candidates) {
    if (-not (Test-Path -LiteralPath $root)) { continue }
    $tool = Get-ChildItem -LiteralPath $root -Filter signtool.exe -Recurse -ErrorAction SilentlyContinue |
      Where-Object { $_.FullName -match '\\x64\\signtool\.exe$' } |
      Sort-Object FullName -Descending |
      Select-Object -First 1
    if ($tool) { return $tool.FullName }
  }

  return $null
}

function Invoke-CodeSigning {
  param(
    [string]$FilePath,
    [string]$SignTool,
    [string]$CertificateThumbprint,
    [string]$CertificatePath,
    [string]$CertificatePasswordEnvName,
    [string]$TimestampUrl,
    [string]$DigestAlgorithm
  )

  if (-not (Test-Path -LiteralPath $FilePath)) {
    throw "Cannot sign missing file: $FilePath"
  }

  $args = @('sign', '/fd', $DigestAlgorithm, '/tr', $TimestampUrl, '/td', $DigestAlgorithm)
  if (-not [string]::IsNullOrWhiteSpace($CertificateThumbprint)) {
    $args += @('/sha1', $CertificateThumbprint)
  } elseif (-not [string]::IsNullOrWhiteSpace($CertificatePath)) {
    if (-not (Test-Path -LiteralPath $CertificatePath)) {
      throw "Signing certificate file was not found: $CertificatePath"
    }
    $password = [Environment]::GetEnvironmentVariable($CertificatePasswordEnvName)
    if ([string]::IsNullOrEmpty($password)) {
      throw "Certificate password env var is required for PFX signing: $CertificatePasswordEnvName"
    }
    $args += @('/f', $CertificatePath, '/p', $password)
  } else {
    throw 'Signing requested but no certificate thumbprint or certificate path was configured.'
  }
  $args += @($FilePath)

  & $SignTool @args *> $null
  if ($LASTEXITCODE -ne 0) {
    throw "signtool failed for $FilePath with exit code $LASTEXITCODE"
  }
}

function Assert-AuthenticodeValid {
  param(
    [string]$FilePath,
    [string]$ExpectedSubject,
    [switch]$Required
  )

  if (-not (Test-Path -LiteralPath $FilePath)) {
    throw "Cannot verify missing file: $FilePath"
  }

  $signature = Get-AuthenticodeSignature -LiteralPath $FilePath
  $subject = if ($signature.SignerCertificate) { $signature.SignerCertificate.Subject } else { '' }
  if ($signature.Status -ne 'Valid') {
    if ($Required) {
      throw "Authenticode signature is not valid for $FilePath. Status=$($signature.Status)"
    }
    return [pscustomobject]@{
      Path = $FilePath
      Status = [string]$signature.Status
      SignerSubject = $subject
    }
  }

  if (-not [string]::IsNullOrWhiteSpace($ExpectedSubject) -and $subject -notlike "*$ExpectedSubject*") {
    throw "Signer subject for $FilePath does not match expected subject. Actual=$subject"
  }

  return [pscustomobject]@{
    Path = $FilePath
    Status = [string]$signature.Status
    SignerSubject = $subject
  }
}

function Assert-ShortRealWindowsBuildPath {
  param([string]$AppRoot)

  $maxAppRootLength = 60
  if ($AppRoot.Length -le $maxAppRootLength) {
    return
  }

  throw @"
Windows build path is too long for the native plugin toolchain.
Current app path length: $($AppRoot.Length)
Maximum supported app path length: $maxAppRootLength

Create a real short Git worktree and run the build there, for example:
  git worktree add C:\src\fullpos-release <branch-or-commit>

Do not rely on subst for release builds; Flutter, CMake and MSBuild can mix
physical and mapped paths in generated files.
"@
}

function New-BuildEnvIfMissing {
  param(
    [string]$AppRoot,
    [string]$ApiBaseUrl,
    [string]$AppBaseUrl,
    [int]$ApiTimeoutMs
  )

  $envPath = Join-Path $AppRoot '.env'
  if (Test-Path -LiteralPath $envPath) {
    Write-Step 'Using existing local .env asset.'
    return $false
  }

  Write-Step 'Creating temporary non-secret .env asset for Windows build.'
  @(
    "API_BASE_URL=$ApiBaseUrl",
    "APP_BASE_URL=$AppBaseUrl",
    "API_TIMEOUT_MS=$ApiTimeoutMs"
  ) | Set-Content -LiteralPath $envPath -Encoding UTF8
  return $true
}

$repoRoot = Get-RepoRoot
$appRelativePath = 'apps\fulltech_app'
$appRoot = Join-Path $repoRoot $appRelativePath
$installerScript = Join-Path $repoRoot 'installer\find_and_build_inno.ps1'

if (-not (Test-Path -LiteralPath (Join-Path $appRoot 'pubspec.yaml'))) {
  throw "Flutter app root not found: $appRoot"
}
if (-not $SkipInstaller -and -not (Test-Path -LiteralPath $installerScript)) {
  throw "Installer build script not found: $installerScript"
}

$createdBuildEnv = $false
$exitCode = 1

try {
  $version = Read-FlutterPubspecVersion -AppRoot $appRoot
  $commitSha = Get-GitCommitSha -RepoRoot $repoRoot

  Write-Step "Repo root: $repoRoot"
  Write-Step "Flutter app root: $appRoot"
  Write-Step "Version source: $appRelativePath\pubspec.yaml -> $($version.PubspecValue)"
  Write-Step "Commit SHA: $commitSha"
  Assert-ShortRealWindowsBuildPath -AppRoot $appRoot
  & (Join-Path $repoRoot 'scripts\build\ensure_vc_redist.ps1')
  $createdBuildEnv = New-BuildEnvIfMissing `
    -AppRoot $appRoot `
    -ApiBaseUrl $ApiBaseUrl `
    -AppBaseUrl $AppBaseUrl `
    -ApiTimeoutMs $ApiTimeoutMs

  Push-Location -LiteralPath $appRoot
  try {
    if (-not $SkipPubGet) {
      Write-Step 'Running flutter pub get'
      & flutter pub get
      if ($LASTEXITCODE -ne 0) {
        $exitCode = $LASTEXITCODE
        throw "flutter pub get failed with exit code $exitCode"
      }
    }

    Write-Step 'Running flutter build windows --release'
    & flutter build windows --release `
      --build-name=$($version.Version) `
      --build-number=$($version.BuildNumber) `
      --dart-define=FULLPOS_PRODUCTION_BUILD=true `
      --dart-define=GUARDIAN_ENABLED=$($GuardianEnabled.ToString().ToLowerInvariant()) `
      --dart-define=API_BASE_URL=$ApiBaseUrl `
      --dart-define=APP_BASE_URL=$AppBaseUrl `
      --dart-define=API_TIMEOUT_MS=$ApiTimeoutMs `
      --dart-define=ALLOW_UNSIGNED_UPDATES_FOR_PRODUCTION=$AllowUnsignedUpdatesForProduction `
      --dart-define=UPDATE_DOWNLOAD_ALLOWED_HOSTS=$UpdateDownloadAllowedHosts
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
      throw "flutter build windows --release failed with exit code $exitCode"
    }
  } finally {
    Pop-Location
  }

  $artifactDir = Join-Path $appRoot 'build\windows\x64\runner\Release'
  $runtimeArtifacts = @(
    (Join-Path $artifactDir 'fullpos_cloud.exe'),
    (Join-Path $artifactDir 'updater\FullposUpdater.exe')
  )

  if ($SignArtifacts) {
    $signTool = Find-SignToolPath -PreferredPath $SignToolPath
    if (-not $signTool) {
      throw 'Signing requested but signtool.exe was not found.'
    }
    Write-Step 'Signing Windows runtime artifacts.'
    foreach ($artifact in $runtimeArtifacts) {
      Invoke-CodeSigning `
        -FilePath $artifact `
        -SignTool $signTool `
        -CertificateThumbprint $SigningCertificateThumbprint `
        -CertificatePath $SigningCertificatePath `
        -CertificatePasswordEnvName $SigningCertificatePasswordEnv `
        -TimestampUrl $SigningTimestampUrl `
        -DigestAlgorithm $SigningDigestAlgorithm
    }
  }

  $signatureReports = foreach ($artifact in $runtimeArtifacts) {
    Assert-AuthenticodeValid `
      -FilePath $artifact `
      -ExpectedSubject $ExpectedSignerSubject `
      -Required:$RequireSigning
  }
  Write-Step 'Runtime Authenticode status:'
  $signatureReports | Format-Table -AutoSize

  if (-not $SkipInstaller) {
    Write-Step 'Running Inno Setup packaging'
    & $installerScript `
      -Version $version.Version `
      -BuildNumber $version.BuildNumber `
      -VersionInfo $version.VersionInfo
    $exitCode = $LASTEXITCODE
    if ($exitCode -ne 0) {
      throw "Inno Setup packaging failed with exit code $exitCode"
    }

    $installerPath = Join-Path $repoRoot "installer\output\FullPOS-Setup-$($version.Version)-$($version.BuildNumber).exe"
    if ($SignArtifacts) {
      $signTool = Find-SignToolPath -PreferredPath $SignToolPath
      if (-not $signTool) {
        throw 'Signing requested but signtool.exe was not found.'
      }
      Write-Step 'Signing Windows installer artifact.'
      Invoke-CodeSigning `
        -FilePath $installerPath `
        -SignTool $signTool `
        -CertificateThumbprint $SigningCertificateThumbprint `
        -CertificatePath $SigningCertificatePath `
        -CertificatePasswordEnvName $SigningCertificatePasswordEnv `
        -TimestampUrl $SigningTimestampUrl `
        -DigestAlgorithm $SigningDigestAlgorithm
    }

    Assert-AuthenticodeValid `
      -FilePath $installerPath `
      -ExpectedSubject $ExpectedSignerSubject `
      -Required:$RequireSigning | Format-Table -AutoSize

    $metadata = Get-InstallerMetadata `
      -InstallerPath $installerPath `
      -Version $version.Version `
      -BuildNumber $version.BuildNumber `
      -CommitSha $commitSha

    Write-Step 'Windows Release artifact metadata:'
    $metadata | Format-List
  } else {
    Write-Step 'Skipping installer packaging by request.'
  }

  Write-Step 'Windows Release build completed successfully.'
  $exitCode = 0
} catch {
  Write-Error $_
} finally {
  if ($createdBuildEnv) {
    Write-Step 'Removing temporary .env asset.'
    Remove-Item -LiteralPath (Join-Path $appRoot '.env') -Force
  }
}

exit $exitCode
