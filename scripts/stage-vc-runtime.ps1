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
# The supplied set is whatever the target architecture's redist actually
# contains, never a hard-coded per-arch list: vcruntime140_1.dll is in
# the x64 CRT, absent from the x86 CRT, and in the ARM64 CRT either
# absent or present as an x64/ARM64EC binary a native ARM64 package
# must not carry (measured in the 14.50 ARM64 redist: every DLL is
# machine 0xAA64 except vcruntime140_1.dll, which is 0x8664). A
# vcruntime140_1.dll whose PE machine is not the target arch is
# therefore not supplied for that arch, whatever folder it sits in. Copying only the DLLs that exist is not
# enough - the destination may already hold a stale copy from another
# architecture (Flutter copies the host x64 runtime into the build
# folder, and an ARM64 redist without vcruntime140_1.dll then has
# nothing to overwrite it with, so the x64 file shipped in the ARM64
# package and makeappx/the loader refused it). Every managed runtime
# DLL already in the destination is therefore removed first, the
# supplied set is copied fresh, and each copied DLL's PE machine type
# is verified against the requested architecture. A managed DLL the
# redist does not supply for this arch must be absent afterwards, not
# inherited.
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

function Get-MicsPeMachine([string]$Path) {
    $bytes = [IO.File]::ReadAllBytes($Path)
    if ($bytes.Length -lt 0x40 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) {
        throw "'$Path' is not a PE executable (no MZ header)"
    }
    $peOffset = [BitConverter]::ToInt32($bytes, 0x3C)
    if ($peOffset -lt 0 -or $peOffset + 6 -gt $bytes.Length -or
        $bytes[$peOffset] -ne 0x50 -or $bytes[$peOffset + 1] -ne 0x45) {
        throw "'$Path' has no PE header"
    }
    return [BitConverter]::ToUInt16($bytes, $peOffset + 4)
}

function Copy-MicsVcRuntime {
    param(
        [Parameter(Mandatory = $true)][ValidateSet("x86", "x64", "arm64")][string]$Arch,
        [Parameter(Mandatory = $true)][string]$Destination,
        [switch]$IncludeUcrt
    )
    $expectedMachine = @{ x86 = 0x014C; x64 = 0x8664; arm64 = 0xAA64 }[$Arch]

    $crtDir = Find-MicsVcCrtDir $Arch
    if (-not $crtDir) {
        throw "VC++ redistributable CRT for $Arch not found under Microsoft Visual Studio\VC\Redist - the staged binaries import VCRUNTIME140.dll and would not start on a clean Windows without it"
    }

    # The supplied set: lower-cased file name -> source path. Only DLLs
    # this arch's redist really contains are in it.
    $supplied = [ordered]@{}
    foreach ($dll in @("vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll")) {
        $src = Join-Path $crtDir $dll
        if (-not (Test-Path -LiteralPath $src)) { continue }
        if ($dll -eq "vcruntime140_1.dll" -and (Get-MicsPeMachine $src) -ne $expectedMachine) {
            Write-Host "vc runtime (${Arch}): $dll in '$crtDir' is not $Arch - not supplied for this arch"
            continue
        }
        $supplied[$dll] = $src
    }
    if (-not $supplied.Contains("vcruntime140.dll")) {
        throw "vcruntime140.dll missing from '$crtDir' - refusing to stage a package that cannot start clean"
    }

    $ucrtDir = $null
    if ($IncludeUcrt) {
        $ucrtDir = Find-MicsUcrtDir $Arch
        if (-not $ucrtDir) {
            throw "UCRT redistributable for $Arch not found under Windows Kits\10\Redist - Windows 7/8 do not ship the UCRT in-box, so the legacy engine would not start there"
        }
        foreach ($file in @(Get-ChildItem -LiteralPath $ucrtDir -Filter "*.dll" -File)) {
            $supplied[$file.Name.ToLowerInvariant()] = $file.FullName
        }
        if (-not $supplied.Contains("ucrtbase.dll")) {
            throw "ucrtbase.dll missing from '$ucrtDir' - refusing to stage a legacy package that cannot start on Windows 7/8"
        }
    }

    if (-not (Test-Path -LiteralPath $Destination)) {
        New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    }
    $destinationFull = [IO.Path]::GetFullPath($Destination)

    # Remove every managed runtime DLL already sitting in the
    # destination root before copying: the ones the redist supplies are
    # replaced fresh, and the ones it does not supply for this arch
    # (a stale host-arch vcruntime140_1.dll, a UCRT forwarder in a
    # modern package, an x86-only forwarder in an x64 legacy package)
    # must not survive into the package. Only the destination root is
    # managed - the runtime loads from beside the binaries.
    $removedStale = @()
    foreach ($existing in @(Get-ChildItem -LiteralPath $destinationFull -File)) {
        $name = $existing.Name.ToLowerInvariant()
        $managed = $name -in @("vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll", "ucrtbase.dll") -or
            $name -like "api-ms-win-*.dll"
        if (-not $managed) { continue }
        if ($supplied.Contains($name) -and
            [IO.Path]::GetFullPath($supplied[$name]) -eq $existing.FullName) { continue }
        Remove-Item -LiteralPath $existing.FullName -Force
        if (-not $supplied.Contains($name)) { $removedStale += $existing.Name }
    }
    foreach ($stale in $removedStale) {
        Write-Host "vc runtime (${Arch}): removed stale $stale - the $Arch redist does not supply it"
    }

    $copied = @()
    foreach ($name in $supplied.Keys) {
        $src = $supplied[$name]
        $dest = Join-Path $destinationFull (Split-Path $src -Leaf)
        if ([IO.Path]::GetFullPath($src) -ne [IO.Path]::GetFullPath($dest)) {
            Copy-Item -LiteralPath $src -Destination $dest -Force
        }
        # The redist folder name claims an architecture; the PE header
        # is the fact. A wrong-arch runtime beside the binaries is the
        # failure this staging exists to prevent, so refuse it here
        # rather than at makeappx or on the user's machine.
        $machine = Get-MicsPeMachine $dest
        if ($machine -ne $expectedMachine) {
            $actual = switch ($machine) {
                0x014C { "x86" } 0x8664 { "x64" } 0xAA64 { "arm64" }
                default { "0x{0:X4}" -f $machine }
            }
            throw "$($dest) is $actual, but -Arch $Arch was requested (source: $src) - refusing to stage a wrong-architecture VC runtime"
        }
        $copied += (Split-Path $src -Leaf)
    }

    Write-Host ("vc runtime ({0}): {1} dll(s) from {2}{3}" -f $Arch, $copied.Count, $crtDir,
        $(if ($ucrtDir) { " + UCRT from $ucrtDir" } else { "" }))
    return $copied
}
