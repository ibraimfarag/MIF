# Combines per-architecture MSIX packages into one .msixbundle for the Store.
#
#   .\scripts\make-msixbundle.ps1 -Packages dist\MICS-0.2.0.0-x64-noservice.msix, dist\MICS-0.2.0.0-arm64-noservice.msix
#
# A bundle is only valid when every package shares Identity Name, Publisher and
# Version and differs only in ProcessorArchitecture - makeappx enforces that
# too, but its error (0x80080204) does not say which field differed, so this
# script reads each package's manifest first and refuses with the actual values.
#
# Today only the x64 package can be built (Flutter publishes no Windows ARM64
# SDK, so there is no ARM64 UI binary - store/README.md). This script exists so
# the day an ARM64 portable build exists, bundling is one command, and so a
# single-architecture "bundle" is refused instead of uploaded by mistake.
# The output is unsigned on purpose: Microsoft re-signs Store submissions.
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string[]]$Packages,
    [string]$Out
)

$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent $PSScriptRoot

function Find-SdkTool([string]$name) {
    $root = "C:\Program Files (x86)\Windows Kits\10\bin"
    if (-not (Test-Path $root)) { return $null }
    $hostArch = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "arm64" } else { "x64" }
    $tools = @(Get-ChildItem $root -Recurse -Filter $name -File -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending)
    $tool = $tools | Where-Object { $_.FullName -match "\\$hostArch\\" } | Select-Object -First 1
    if (-not $tool) { $tool = $tools | Where-Object { $_.FullName -match '\\x64\\' } | Select-Object -First 1 }
    return $tool
}

if ($Packages.Count -lt 2) {
    throw "A bundle needs at least two packages (one per architecture); got $($Packages.Count). Upload a single .msix as-is instead of bundling it."
}

# Read Identity from each package's AppxManifest.xml (an MSIX is a zip).
Add-Type -AssemblyName System.IO.Compression.FileSystem
$infos = @()
foreach ($pkg in $Packages) {
    if (-not (Test-Path -LiteralPath $pkg)) { throw "Package '$pkg' does not exist" }
    $pkgPath = (Resolve-Path -LiteralPath $pkg).Path
    $zip = [IO.Compression.ZipFile]::OpenRead($pkgPath)
    try {
        $entry = $zip.Entries | Where-Object { $_.FullName -eq "AppxManifest.xml" } | Select-Object -First 1
        if (-not $entry) { throw "'$pkgPath' contains no AppxManifest.xml - it is not an MSIX package" }
        $reader = New-Object IO.StreamReader($entry.Open())
        try { [xml]$manifest = $reader.ReadToEnd() } finally { $reader.Dispose() }
    } finally { $zip.Dispose() }
    $id = $manifest.Package.Identity
    if (-not $id) { throw "'$pkgPath' manifest has no Identity element" }
    $infos += [pscustomobject]@{
        Path         = $pkgPath
        Name         = [string]$id.Name
        Publisher    = [string]$id.Publisher
        Version      = [string]$id.Version
        Architecture = [string]$id.ProcessorArchitecture
    }
    Write-Host ("{0}  {1}  {2}  {3}" -f $infos[-1].Architecture, $infos[-1].Name, $infos[-1].Version, (Split-Path $pkgPath -Leaf))
}

$first = $infos[0]
foreach ($info in $infos | Select-Object -Skip 1) {
    foreach ($field in @("Name", "Publisher", "Version")) {
        if ($info.$field -ne $first.$field) {
            throw "Bundle refused: $field differs - '$($first.$field)' ($($first.Architecture)) vs '$($info.$field)' ($($info.Architecture)). Every package in a bundle must share identity, publisher and version; rebuild them from the same store config."
        }
    }
}
$archs = @($infos | ForEach-Object { $_.Architecture })
if (($archs | Sort-Object -Unique).Count -ne $archs.Count) {
    throw "Bundle refused: architecture repeats ($($archs -join ', ')). One package per architecture."
}
if ($archs -contains "") { throw "Bundle refused: a package declares no ProcessorArchitecture (neutral packages do not belong in an architecture bundle)" }

$makeappx = Find-SdkTool "makeappx.exe"
if (-not $makeappx) { throw "makeappx.exe not found under C:\Program Files (x86)\Windows Kits\10\bin (install the Windows SDK)" }

if (-not $Out) {
    $Out = Join-Path $repo ("dist\MICS-{0}-{1}.msixbundle" -f $first.Version, (($archs | Sort-Object) -join "-"))
}
$Out = [IO.Path]::GetFullPath($Out)
$outDir = Split-Path -Parent $Out
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }

# makeappx bundle takes a directory (or a mapping file); stage copies so the
# input folder never picks up unrelated packages sitting next to the inputs.
# Two inputs with the same leaf name would overwrite each other in the
# stage and bundle one architecture twice under two manifest reads.
$leaves = @($infos | ForEach-Object { Split-Path $_.Path -Leaf })
if (($leaves | Sort-Object -Unique).Count -ne $leaves.Count) {
    throw "Bundle refused: two packages share a file name ($($leaves -join ', ')); rename one so the stage cannot overwrite it"
}
foreach ($info in $infos) {
    if ([string]::Equals($Out, $info.Path, [StringComparison]::OrdinalIgnoreCase)) {
        throw "Bundle refused: -Out names one of the input packages ($Out)"
    }
}
$stage = Join-Path ([IO.Path]::GetTempPath()) ("mics-msixbundle-" + [guid]::NewGuid().ToString("N"))
if (Test-Path $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
New-Item -ItemType Directory -Path $stage -Force | Out-Null
foreach ($info in $infos) { Copy-Item -LiteralPath $info.Path -Destination $stage }

if (Test-Path -LiteralPath $Out) { Remove-Item -LiteralPath $Out -Force }
try {
    & $makeappx.FullName bundle /o /d $stage /p $Out /bv $first.Version
    if ($LASTEXITCODE -ne 0) { throw "makeappx bundle failed with exit code $LASTEXITCODE" }
} finally {
    Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
}

$hash = (Get-FileHash -LiteralPath $Out -Algorithm SHA256).Hash
$sizeMb = [Math]::Round((Get-Item $Out).Length / 1MB, 2)
Write-Host ""
Write-Host ("bundle : {0}" -f $Out)
Write-Host ("arch   : {0}" -f (($archs | Sort-Object) -join ", "))
Write-Host ("size   : {0} MB" -f $sizeMb)
Write-Host ("sha256 : {0}" -f $hash)
Write-Host "signature: none (Store submission shape - Microsoft re-signs after certification)"
