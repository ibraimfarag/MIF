<#
.SYNOPSIS
  Builds the MICS Legacy UI (WinForms, .NET Framework 4.5) with the csc.exe
  that ships with the .NET Framework. No NuGet, no SDK, no downloads:
  a Windows 7 machine with .NET Framework 4.5+ can rebuild it as-is.

.EXAMPLE
  .\build.ps1            # x86 (default) -> bin\x86\MICS-Legacy.exe
  .\build.ps1 -Arch x64  # x64          -> bin\x64\MICS-Legacy.exe
#>
param(
    [ValidateSet('x86', 'x64')]
    [string]$Arch = 'x86'
)
$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$outDir = Join-Path $root "bin\$Arch"
$outExe = Join-Path $outDir 'MICS-Legacy.exe'
New-Item -ItemType Directory -Force $outDir | Out-Null

# csc.exe from the .NET Framework itself (present wherever 4.5+ is).
$frameworkDir = if ($Arch -eq 'x86') {
    "$env:WINDIR\Microsoft.NET\Framework\v4.0.30319"
} else {
    "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319"
}
$csc = Join-Path $frameworkDir 'csc.exe'
if (-not (Test-Path $csc)) {
    # Fall back to the other bitness: /platform decides the PE machine type.
    $alt = if ($Arch -eq 'x86') {
        "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
    } else {
        "$env:WINDIR\Microsoft.NET\Framework\v4.0.30319\csc.exe"
    }
    if (Test-Path $alt) { $csc = $alt; $frameworkDir = Split-Path $alt }
    else { throw "csc.exe not found under $env:WINDIR\Microsoft.NET - install .NET Framework 4.5 or later." }
}

$sources = Get-ChildItem (Join-Path $root 'src') -Filter '*.cs' |
    Sort-Object Name | ForEach-Object { $_.FullName }
if (-not $sources) { throw 'no C# sources under legacy\src' }

$references = @(
    'System.dll',
    'System.Core.dll',
    'System.Drawing.dll',
    'System.Windows.Forms.dll',
    'System.Web.Extensions.dll'
) | ForEach-Object { "/reference:$(Join-Path $frameworkDir $_)" }

# /langversion:5 keeps the source honest for the 4.5-era compiler, and the
# reference set above is the whole dependency list (all in-box framework).
& $csc /nologo /target:winexe "/platform:$Arch" /optimize+ /debug- `
    /langversion:5 /codepage:65001 "/win32icon:$(Join-Path $root '..\assets\icons\mics.ico')" "/out:$outExe" $references $sources
if ($LASTEXITCODE -ne 0) { throw "csc failed with exit code $LASTEXITCODE" }

Copy-Item (Join-Path $root 'app.config') "$outExe.config" -Force

# Verify the PE machine type really is the architecture that was asked for.
$bytes = [IO.File]::ReadAllBytes($outExe)
$peOffset = [BitConverter]::ToInt32($bytes, 0x3C)
$machine = [BitConverter]::ToUInt16($bytes, $peOffset + 4)
$expected = if ($Arch -eq 'x86') { 0x014C } else { 0x8664 }
if ($machine -ne $expected) {
    throw ("PE machine 0x{0:X4} does not match {1} (expected 0x{2:X4})" -f $machine, $Arch, $expected)
}
$hash = (Get-FileHash $outExe -Algorithm SHA256).Hash
Write-Host ("Built {0} ({1}, PE machine 0x{2:X4}, {3} bytes)" -f `
    $outExe, $Arch, $machine, $bytes.Length)
Write-Host "SHA256 $hash"
