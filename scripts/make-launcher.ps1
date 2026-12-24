<#
.SYNOPSIS
  Builds the MICS launcher (install / update / repair front door).

.DESCRIPTION
  Compiles installer\launcher.nsi with NSIS into
  dist\MICS-launcher-<version>-x64.exe. The launcher runs the
  MICS-setup-*.exe beside it; it downloads nothing.
#>
[CmdletBinding()]
param(
  [string]$Version,
  [string]$Makensis,
  [string]$Out,
  [ValidateSet("x64", "arm64")][string]$Arch = "x64",
  [switch]$Sign
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
if (-not $Version) {
  $line = Select-String -Path (Join-Path $root "engine\Cargo.toml") -Pattern '^version\s*=\s*"([^"]+)"' | Select-Object -First 1
  if (-not $line) { throw "cannot read the version from engine\Cargo.toml" }
  $Version = $line.Matches[0].Groups[1].Value
}
if ($Version -notmatch '^\d+\.\d+\.\d+$') { Write-Output "RESULT: FAIL - -Version '$Version' is not a three-part release version"; exit 1 }
if (-not $Out) { $Out = Join-Path $root "dist\MICS-launcher-$Version-$Arch.exe" }
$Out = [IO.Path]::GetFullPath($Out)
if (-not $Makensis) {
  $candidates = @()
  $onPath = Get-Command makensis.exe -ErrorAction SilentlyContinue
  if ($onPath) { $candidates += $onPath.Source }
  $candidates += (Get-ChildItem "$env:LOCALAPPDATA\mics-tools", "$env:ProgramFiles\NSIS", "${env:ProgramFiles(x86)}\NSIS" -Filter makensis.exe -Recurse -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
  $candidates = @($candidates | Where-Object { $_ -and (Test-Path $_) })
  if ($candidates.Count -eq 0) { Write-Output "RESULT: FAIL - makensis.exe not found"; exit 1 }
  $Makensis = $candidates[0]
}
New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Out) | Out-Null
if (Test-Path -LiteralPath $Out) { Remove-Item -LiteralPath $Out -Force }
& $Makensis /V2 /NOCD "/DVERSION=$Version" "/DARCH=$Arch" "/DOUTFILE=$Out" (Join-Path $root "installer\launcher.nsi")
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $Out)) { Write-Output "RESULT: FAIL - makensis exited $LASTEXITCODE"; exit 1 }
if ($Sign) {
  . (Join-Path $PSScriptRoot "signing-identity.ps1")
  Invoke-MicsSignFiles -Files @($Out) -ScriptRoot $PSScriptRoot
}
$hash = (Get-FileHash $Out -Algorithm SHA256).Hash
Write-Output ("MICS {0} launcher ({1})" -f $Version, $Arch)
Write-Output ("  exe   : {0}  ({1:N1} MB)" -f $Out, ((Get-Item $Out).Length / 1MB))
Write-Output ("  sha256: {0}" -f $hash)
Write-Output "RESULT: PASS"
