<#
.SYNOPSIS
  Deletes the throwaway signing key material a release job created in TEMP.

.DESCRIPTION
  scripts/codesign-cert.ps1 keeps the self-signed fallback identity as a PFX
  (plus its password file) in %TEMP%\mics-signing so every signing step in
  one job - portable, installer, launcher, MSIX - signs with the SAME
  identity. That is why make-release.ps1 must not delete the folder when it
  returns: the steps after it still need the key. The folder is deleted
  here instead, from an always() step at the end of each Windows release
  job, after the last signing step and whether the job passed or failed.

  Robust on purpose: a private key that survives the job is the failure
  this script exists to prevent, so removal is retried (a just-exited
  signtool can hold the PFX open for a moment), read-only attributes are
  cleared first, and the script exits non-zero if anything is still there
  after the retries instead of reporting a cleanup that did not happen.

  -PfxPath additionally deletes one named temp PFX (the MICS_PFX_B64 copy
  make-release.ps1 writes); with -SkipFolder only that file is removed and
  the shared job folder is left for the later signing steps.

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File scripts\cleanup-signing-key.ps1

.NOTES
  ASCII only on purpose: Windows PowerShell 5.1 decodes .ps1 files as ANSI.
#>
param(
  [string]$PfxPath,
  [switch]$SkipFolder
)

$ErrorActionPreference = "Stop"

function Remove-WithRetry([string]$path) {
  if (-not (Test-Path -LiteralPath $path)) {
    Write-Host "signing cleanup: $path already gone"
    return $true
  }
  for ($attempt = 1; $attempt -le 10; $attempt++) {
    try {
      Get-ChildItem -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue |
        ForEach-Object { $_.Attributes = $_.Attributes -band (-bnot [IO.FileAttributes]::ReadOnly) }
      Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction Stop
    } catch {
      if ($attempt -eq 10) {
        Write-Host "signing cleanup: could not remove $path - $($_.Exception.Message)"
      }
    }
    if (-not (Test-Path -LiteralPath $path)) {
      Write-Host "signing cleanup: removed $path"
      return $true
    }
    Start-Sleep -Milliseconds (250 * $attempt)
  }
  Write-Host "signing cleanup: $path still exists after 10 attempts"
  return $false
}

$ok = $true
if ($PfxPath) {
  if (-not (Remove-WithRetry $PfxPath)) { $ok = $false }
}
if (-not $SkipFolder) {
  $keyDir = Join-Path $env:TEMP "mics-signing"
  if (-not (Remove-WithRetry $keyDir)) { $ok = $false }
}

if (-not $ok) {
  Write-Output "RESULT: FAIL - throwaway signing key material survived cleanup"
  exit 1
}
Write-Output "RESULT: PASS - no throwaway signing key material left in TEMP"
exit 0
