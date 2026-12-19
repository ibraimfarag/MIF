# Runs the Windows App Certification Kit (WACK) against a packed MSIX - the same
# technical tests Store certification runs first, measured locally before upload
# (store/privacy-support-checklist.md, docs/STORE.md).
#
#   .\scripts\verify-wack.ps1 -Package dist\MICS-0.2.0.0-x64-noservice.msix
#   .\scripts\verify-wack.ps1 -Package <file.msixbundle> -Report build\wack.xml
#
# What this does NOT prove: that certification will pass. WACK is the technical
# half only - restricted-capability approval, the security-tool category policy
# and the listing review are Microsoft's, and no local run answers them
# (docs/SIGNING.md section 3). A PASS here means "no technical blocker found",
# nothing more.
#
# appcert.exe needs an elevated, interactive session (Microsoft: admin rights,
# active user session, not Session 0), so this script refuses to run unelevated
# instead of letting appcert fail with a bare "requires elevation".
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string]$Package,
    [string]$Report
)

$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent $PSScriptRoot

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw "WACK needs an elevated PowerShell (appcert.exe requires administrator rights in an active user session). Re-run this script from an elevated prompt - nothing was tested."
}

if (-not (Test-Path -LiteralPath $Package)) { throw "Package '$Package' does not exist - pack it first with scripts\make-msix.ps1" }
$Package = (Resolve-Path -LiteralPath $Package).Path
if ([IO.Path]::GetExtension($Package) -notin @(".msix", ".msixbundle", ".appx", ".appxbundle")) {
    throw "Package '$Package' is not an .msix/.msixbundle - WACK tests packages, not installers or folders"
}

$appcert = "C:\Program Files (x86)\Windows Kits\10\App Certification Kit\appcert.exe"
if (-not (Test-Path -LiteralPath $appcert)) {
    throw "appcert.exe not found at '$appcert' - install the Windows SDK with the Windows App Certification Kit component"
}

if (-not $Report) {
    $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $Report = Join-Path $repo ("build\wack-report-{0}.xml" -f $stamp)
}
$Report = [IO.Path]::GetFullPath($Report)
if ([IO.Path]::GetExtension($Report) -ne ".xml") { throw "Report path must end in .xml (appcert rejects anything else), got '$Report'" }
$reportDir = Split-Path -Parent $Report
if (-not (Test-Path $reportDir)) { New-Item -ItemType Directory -Path $reportDir -Force | Out-Null }
# appcert refuses to overwrite an existing report; a stale report read as a
# fresh result would be worse than no report, so remove it up front.
if (Test-Path -LiteralPath $Report) { Remove-Item -LiteralPath $Report -Force }

Write-Host "package : $Package"
Write-Host "report  : $Report"
Write-Host "resetting WACK state ..."
& $appcert reset
if ($LASTEXITCODE -ne 0) { throw "appcert reset failed with exit code $LASTEXITCODE" }

Write-Host "running WACK (this installs and launches the app; it takes minutes) ..."
$sw = [Diagnostics.Stopwatch]::StartNew()
& $appcert test -appxpackagepath $Package -reportoutputpath $Report
$code = $LASTEXITCODE
$sw.Stop()
# appcert exit codes: 0 = done, 1 = done but the report needs finalizing.
if ($code -eq 1) {
    Write-Host "appcert asks for report finalization ..."
    & $appcert finalizereport -reportfilepath $Report
    if ($LASTEXITCODE -ne 0) { throw "appcert finalizereport failed with exit code $LASTEXITCODE" }
} elseif ($code -ne 0) {
    throw "appcert test failed with exit code $code - no result was produced"
}
if (-not (Test-Path -LiteralPath $Report)) { throw "appcert finished but wrote no report at '$Report'" }

[xml]$xml = Get-Content -LiteralPath $Report -Raw
$overall = $xml.REPORT.OVERALL_RESULT
$tests = @($xml.SelectNodes("/REPORT/REQUIREMENTS/REQUIREMENT/TEST"))
$failed = @($tests | Where-Object { $_.RESULT -ne "PASS" })

Write-Host ""
Write-Host ("overall : {0}  ({1:N1} s, {2} tests, {3} not passing)" -f $overall, $sw.Elapsed.TotalSeconds, $tests.Count, $failed.Count)
foreach ($t in $failed) {
    Write-Host ("  {0,-8} {1}" -f $t.RESULT, $t.NAME)
}
Write-Host "report  : $Report"
Write-Host ""
Write-Host "WACK is the technical half of certification only; capability approval and"
Write-Host "the listing/category review remain Microsoft's decision (docs/SIGNING.md s3)."

if ($overall -eq "FAIL") { exit 1 }
exit 0
