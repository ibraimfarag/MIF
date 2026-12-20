# App-local Microsoft VC++ runtime for a staged package folder.
#
# mics_app.exe imports MSVCP140/VCRUNTIME140/VCRUNTIME140_1 and
# mics-engine.exe imports VCRUNTIME140 (measured with dumpbin /imports,
# 2026-12-20); neither the portable folder nor the MSIX carried them, so
# on a clean Windows without the VC++ redistributable the app would not
# start at all. The Store package and the legacy package therefore stage
# the runtime DLLs beside the binaries - the app-local deployment
# Microsoft supports for exactly this.
#
# -IncludeUcrt adds ucrtbase.dll + the api-ms-win-crt-* forwarders from
# the Windows SDK redist: Windows 10/11 ship the UCRT in-box, Windows
# 7/8/8.1 do not (it arrived as KB2999226 / the redistributable), so the
# legacy package needs them and the modern one must not carry them.
#
# Dot-source this file, then:
#   Copy-MicsVcRuntime -Arch x64 -Destination $stage [-IncludeUcrt]
#
# ASCII only: Windows PowerShell 5.1 decodes .ps1 files as ANSI.

function Find-MicsVcCrtDir([string]$Arch) {
    $roots = @(
        (Join-Path $env:ProgramFiles "Microsoft Visual Studio"),
        (Join-Path ${env:ProgramFiles(x86)} "Microsoft Visual Studio")
    )
    $found = @()
    foreach ($root in $roots) {
        if (-not (Test-Path -LiteralPath $root)) { continue }
        $found += @(Get-ChildItem -LiteralPath $root -Recurse -Filter "vcruntime140.dll" -File -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -match "\\VC\\Redist\\MSVC\\[^\\]+\\$Arch\\Microsoft\.VC\d+\.CRT\\" })
    }
    if (-not $found) { return $null }
    # Newest redist version wins; the path carries it as a directory name.
    return ($found | Sort-Object FullName -Descending | Select-Object -First 1).DirectoryName
}

function Find-MicsUcrtDir([string]$Arch) {
    $root = Join-Path ${env:ProgramFiles(x86)} "Windows Kits\10\Redist"
    if (-not (Test-Path -LiteralPath $root)) { return $null }
    $found = @(Get-ChildItem -LiteralPath $root -Recurse -Filter "ucrtbase.dll" -File -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -match "\\ucrt\\DLLs\\$Arch\\" })
    if (-not $found) { return $null }
    return ($found | Sort-Object FullName -Descending | Select-Object -First 1).DirectoryName
}

function Copy-MicsVcRuntime {
    param(
        [Parameter(Mandatory = $true)][ValidateSet("x86", "x64", "arm64")][string]$Arch,
        [Parameter(Mandatory = $true)][string]$Destination,
        [switch]$IncludeUcrt
    )
    $crtDir = Find-MicsVcCrtDir $Arch
    if (-not $crtDir) {
        throw "VC++ redistributable CRT for $Arch not found under Microsoft Visual Studio\VC\Redist - the staged binaries import VCRUNTIME140.dll and would not start on a clean Windows without it"
    }
    $copied = @()
    foreach ($dll in @("vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll")) {
        $src = Join-Path $crtDir $dll
        if (Test-Path -LiteralPath $src) {
            Copy-Item -LiteralPath $src -Destination (Join-Path $Destination $dll) -Force
            $copied += $dll
        }
    }
    if ("vcruntime140.dll" -notin $copied) {
        throw "vcruntime140.dll missing from '$crtDir' - refusing to stage a package that cannot start clean"
    }
    if ($IncludeUcrt) {
        $ucrtDir = Find-MicsUcrtDir $Arch
        if (-not $ucrtDir) {
            throw "UCRT redistributable for $Arch not found under Windows Kits\10\Redist - Windows 7/8 do not ship the UCRT in-box, so the legacy engine would not start there"
        }
        foreach ($file in @(Get-ChildItem -LiteralPath $ucrtDir -Filter "*.dll" -File)) {
            Copy-Item -LiteralPath $file.FullName -Destination (Join-Path $Destination $file.Name) -Force
            $copied += $file.Name
        }
    }
    Write-Host ("vc runtime ({0}): {1} dll(s) from {2}" -f $Arch, $copied.Count, $crtDir)
    return $copied
}
