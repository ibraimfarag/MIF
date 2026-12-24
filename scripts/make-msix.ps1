# Packages the portable build as an MSIX - the artifact the free Microsoft Store
# signing route needs (docs/SIGNING.md route A, D-036).
#
# What this script does NOT claim: that the package will pass Store certification.
# Packing and signing prove the *local* half - the manifest is valid, the payload
# is complete, the signature verifies - and nothing about the three unknowns the
# document lists (restricted-capability approval, whether a packaged service can
# still write the real hosts file and drive the firewall, and whether the product
# category certifies at all). `-Install` measures the first of those here.
#
#   .\scripts\make-msix.ps1                                  # pack, unsigned
#   .\scripts\make-msix.ps1 -SelfSigned -Install             # pack, sign locally, install
#   .\scripts\make-msix.ps1 -Publisher "CN=..., O=..." -Thumbprint <sha1>
#   .\scripts\make-msix.ps1 -StoreConfig store\store.config.json   # Store submission package
#
# -StoreConfig reads the Partner Center identity from a JSON file copied from
# store\store.config.template.json (store/README.md lists the exact values).
# In that mode the script refuses placeholders, signing/install flags and a
# non-zero fourth version part, because a submission package is uploaded
# unsigned and Microsoft re-signs it. -Arch stamps ProcessorArchitecture and
# verifies the PE machine type of the payload matches, so an x64 build can
# never be mislabelled arm64 (no ARM64 UI binary exists yet - Flutter ships
# no Windows ARM64 SDK).
#
# The self-signed mode exists for the same reason it exists in sign.ps1: it makes
# the *pipeline* testable on a machine that has no CA certificate. It does not
# make a package a stranger's Windows will trust - that is the Store's signature
# or OSSign's, never ours.
[CmdletBinding()]
param(
    # The portable build to package. make-release.ps1 produces it.
    [string]$Source = "dist\MICS-portable",
    [string]$Out,
    # Identity Name. The Store assigns its own (Partner Center -> Product identity)
    # and it must be used verbatim for a Store submission; this default is what a
    # sideloaded test package uses.
    [string]$Identity = "MICS.Desktop",
    [string]$Version = "0.1.0.0",
    [string]$DisplayName = "MICS",
    [string]$PublisherDisplayName = "KullWorks",
    [string]$Description = "Local security posture, detection and hardening for Windows. No account, no telemetry, works offline.",
    # The certificate subject. MSIX requires this to match the signing
    # certificate exactly, so with -SelfSigned it is taken from the certificate
    # instead of being passed in.
    [string]$Publisher,
    # Which shape of the product to package. `Packaged` declares MICSHelper as a
    # desktop6:Service (the full product, and the shape that needs an administrator
    # to install and two restricted capabilities Microsoft approves per app).
    # `None` declares no service at all (installs without an administrator, needs no
    # restricted capability, and has no privileged half unless a helper is installed
    # separately).
    [ValidateSet("Packaged", "None")]
    [string]$ServiceMode = "Packaged",
    [ValidateSet("x64", "arm64")]
    [string]$Arch = "x64",
    # Partner Center identity file (store\store.config.json). Explicit
    # parameters override the file; the file overrides the defaults above.
    [string]$StoreConfig,
    [switch]$SelfSigned,
    [string]$Thumbprint,
    # Sign a copy and leave the machine's state alone unless this is passed.
    [switch]$Install,
    [string]$StageDir
)

$ErrorActionPreference = "Stop"
$repo = Split-Path -Parent $PSScriptRoot

if ($StoreConfig) {
    if ($SelfSigned -or $Thumbprint -or $Install) {
        throw "-StoreConfig builds the unsigned submission package Microsoft re-signs; -SelfSigned/-Thumbprint/-Install are local-test flags and cannot be combined with it"
    }
    if (-not (Test-Path -LiteralPath $StoreConfig)) { throw "Store config '$StoreConfig' does not exist - copy store\store.config.template.json to store\store.config.json and fill it from Partner Center (store/README.md)" }
    $cfg = Get-Content -LiteralPath $StoreConfig -Raw | ConvertFrom-Json
    foreach ($field in @("identityName", "publisher", "publisherDisplayName", "displayName", "version")) {
        $value = [string]$cfg.$field
        if (-not $value -or $value -match '__[A-Z][A-Z_]*__') {
            throw "Store config field '$field' is missing or still a placeholder ('$value') - copy the exact value from Partner Center > Product management > Product identity"
        }
    }
    if ([string]$cfg.publisher -notmatch '^CN=') {
        throw "Store config publisher must be the Partner Center distinguished name starting 'CN=' (Package/Identity/Publisher), got '$($cfg.publisher)'"
    }
    if (-not $PSBoundParameters.ContainsKey("Identity")) { $Identity = [string]$cfg.identityName }
    if (-not $PSBoundParameters.ContainsKey("Publisher")) { $Publisher = [string]$cfg.publisher }
    if (-not $PSBoundParameters.ContainsKey("PublisherDisplayName")) { $PublisherDisplayName = [string]$cfg.publisherDisplayName }
    if (-not $PSBoundParameters.ContainsKey("DisplayName")) { $DisplayName = [string]$cfg.displayName }
    if (-not $PSBoundParameters.ContainsKey("Version")) { $Version = [string]$cfg.version }
    if ($cfg.description -and -not $PSBoundParameters.ContainsKey("Description")) { $Description = [string]$cfg.description }
    if ($cfg.arch -and -not $PSBoundParameters.ContainsKey("Arch")) {
        if ([string]$cfg.arch -notin @("x64", "arm64")) { throw "Store config arch must be x64 or arm64, got '$($cfg.arch)'" }
        $Arch = [string]$cfg.arch
    }
    if ($cfg.serviceMode -and -not $PSBoundParameters.ContainsKey("ServiceMode")) {
        if ([string]$cfg.serviceMode -notin @("Packaged", "None")) { throw "Store config serviceMode must be Packaged or None, got '$($cfg.serviceMode)'" }
        $ServiceMode = [string]$cfg.serviceMode
    }
    Write-Host "store config: $StoreConfig (identity $Identity, $Arch, service $ServiceMode)"
}

function Find-SdkTool([string]$name) {
    $root = "C:\Program Files (x86)\Windows Kits\10\bin"
    if (-not (Test-Path $root)) { return $null }
    # Prefer the host architecture's tool: an ARM64 runner's SDK may carry
    # only arm64 tools, and hard-coding x64 made packing there depend on
    # emulation existing.
    $hostArch = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "arm64" } else { "x64" }
    $tools = @(Get-ChildItem $root -Recurse -Filter $name -File -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending)
    $tool = $tools | Where-Object { $_.FullName -match "\\$hostArch\\" } | Select-Object -First 1
    if (-not $tool) { $tool = $tools | Where-Object { $_.FullName -match '\\x64\\' } | Select-Object -First 1 }
    return $tool
}

function ConvertTo-XmlText([string]$value) {
    # Manifest tokens land in attributes and element text. A publisher or
    # description carrying & or a quote used to produce invalid XML (or,
    # crafted, extra manifest elements); escape instead of trusting input.
    return [System.Security.SecurityElement]::Escape($value)
}

# --- inputs -------------------------------------------------------------------

$makeappx = Find-SdkTool "makeappx.exe"
if (-not $makeappx) { throw "makeappx.exe not found under C:\Program Files (x86)\Windows Kits\10\bin (install the Windows SDK, or the Microsoft.Windows.SDK.BuildTools NuGet package)" }

if ($Version -notmatch '^\d{1,5}\.\d{1,5}\.\d{1,5}\.\d{1,5}$') { throw "Version must be four numeric parts (major.minor.build.revision), got '$Version'" }
foreach ($part in $Version.Split('.')) { if ([int]$part -gt 65535) { throw "Version part '$part' exceeds 65535" } }
if ($Version -match '^0\.0\.0\.0$') { throw "Version 0.0.0.0 is not a release version" }
if ($StoreConfig -and $Version.Split('.')[3] -ne '0') {
    throw "Store version '$Version' has a non-zero fourth part; the Store reserves it, so a submission version ends in .0 (e.g. 0.2.0.0)"
}

if (-not (Test-Path -LiteralPath $Source)) { throw "Source '$Source' does not exist - run scripts\make-release.ps1 first" }
$Source = (Resolve-Path -LiteralPath $Source).Path

foreach ($required in @("mics_app.exe", "mics-engine.exe", "flutter_windows.dll")) {
    if (-not (Test-Path -LiteralPath (Join-Path $Source $required))) { throw "Source '$Source' is missing $required - this is not a portable build" }
}

# The manifest architecture must describe the payload, not the wish: read the
# COFF machine field of both executables and refuse a mismatch. This is what
# stops an x64 portable build being packed as arm64 while no ARM64 UI exists.
function Get-PeMachine([string]$path) {
    $bytes = [IO.File]::ReadAllBytes($path)
    if ($bytes.Length -lt 0x40 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { throw "'$path' is not a PE executable" }
    $peOffset = [BitConverter]::ToInt32($bytes, 0x3C)
    return [BitConverter]::ToUInt16($bytes, $peOffset + 4)
}
$expectedMachine = if ($Arch -eq "arm64") { 0xAA64 } else { 0x8664 }
# Every PE in the package root, not only the two executables: a stray x64
# flutter_windows.dll beside ARM64 executables packs fine and then fails
# to load on the user's machine. The VC/UCRT runtime DLLs are the one
# exception: stage-vc-runtime.ps1 restages them from this arch's redist
# below and removes any it does not supply, so a stale host-arch copy in
# the source (Flutter copies the x64 vcruntime140_1.dll into an ARM64
# build folder) is repaired by staging, not a reason to refuse the pack.
# The staged folder is swept again after staging, so nothing wrong-arch
# reaches makeappx either way.
$payloadPes = @(Get-ChildItem -LiteralPath $Source -File |
    Where-Object { $_.Extension -in @(".exe", ".dll") } |
    Where-Object { $_.Name.ToLowerInvariant() -notin @("vcruntime140.dll", "vcruntime140_1.dll", "msvcp140.dll", "ucrtbase.dll") -and $_.Name -notlike "api-ms-win-*.dll" } |
    ForEach-Object { $_.Name })
foreach ($exe in $payloadPes) {
    $machine = Get-PeMachine (Join-Path $Source $exe)
    if ($machine -ne $expectedMachine) {
        $actual = switch ($machine) { 0x8664 { "x64" } 0xAA64 { "arm64" } default { "0x{0:X4}" -f $machine } }
        throw "$exe in '$Source' is $actual, but -Arch $Arch was requested. Pack the $actual build with -Arch $actual, or supply a real $Arch portable build (the engine builds for ARM64, the Flutter UI does not yet)."
    }
}

$signing = $null
if ($SelfSigned) {
    $signing = & (Join-Path $PSScriptRoot "codesign-cert.ps1") -Publisher "Mourad Ibrahim (MI CS)"
    $Publisher = $signing.Subject
    Write-Host "publisher from the self-signed certificate: $Publisher"
} elseif ($Thumbprint) {
    if (-not $Publisher) { throw "-Thumbprint needs -Publisher: MSIX requires the manifest Publisher to equal the certificate subject, and only the certificate knows it" }
}
if (-not $Publisher) {
    # The manifest needs a publisher even for a packing-only run, and the only
    # subject this repository can name is the one D-016 pins for the self-signed
    # identity. Say so rather than inventing a name.
    $Publisher = "CN=MI CS Code Signing, O=Mourad Ibrahim (MI CS)"
    Write-Host "no -Publisher given: using the project's own subject '$Publisher' (only a package signed by that certificate will install)"
}

if (-not $Out) {
    # The two shapes are different products, so they get different file names and
    # neither can silently overwrite the other.
    $suffix = if ($ServiceMode -eq "None") { "-noservice" } else { "" }
    $Out = Join-Path $repo ("dist\MICS-{0}-{1}{2}.msix" -f $Version, $Arch, $suffix)
}
$Out = [IO.Path]::GetFullPath($Out)
$outDir = Split-Path -Parent $Out
if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir -Force | Out-Null }

# --- stage --------------------------------------------------------------------

$stage = if ($StageDir) { [IO.Path]::GetFullPath($StageDir) } elseif ($Arch -eq "x64") { Join-Path $repo "build\msix-stage" } else { Join-Path $repo "build\msix-stage-$Arch" }
# The stage directory is deleted and recreated, so refuse anything that is not a
# scratch path: the repository, its parent, a drive root, or the source itself.
foreach ($forbidden in @($repo, (Split-Path $repo -Parent), [IO.Path]::GetPathRoot($repo), $Source)) {
    $bad = ([IO.Path]::GetFullPath($forbidden)).TrimEnd('\')
    $stageFull = $stage.TrimEnd('\')
    # Equality is not enough: a stage that contains the source (or the
    # repo), or sits inside it, is deleted recursively below either way.
    if ($stageFull -eq $bad -or $bad.StartsWith($stageFull + '\', [StringComparison]::OrdinalIgnoreCase) -or
        ($stageFull.StartsWith($bad + '\', [StringComparison]::OrdinalIgnoreCase) -and $bad -eq $Source.TrimEnd('\'))) {
        throw "Refusing to use '$stage' as the stage directory - it is not a scratch path"
    }
}
if ((Test-Path -LiteralPath $stage) -and ((Get-Item -LiteralPath $stage -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
    throw "Refusing to use '$stage' as the stage directory - it is a reparse point"
}
if ($Out.TrimEnd('\').StartsWith($stage.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase) -or
    $Out.TrimEnd('\').StartsWith($Source.TrimEnd('\') + '\', [StringComparison]::OrdinalIgnoreCase)) {
    throw "Refusing to write the package inside the stage or source directory: $Out"
}
if (Test-Path $stage) { Remove-Item -LiteralPath $stage -Recurse -Force }
New-Item -ItemType Directory -Path $stage -Force | Out-Null

Write-Host "staging $Source -> $stage"
$sw = [Diagnostics.Stopwatch]::StartNew()
Copy-Item -Path (Join-Path $Source '*') -Destination $stage -Recurse -Force

# The sparse package is the unpackaged build's identity grant; inside the
# full package it is dead weight with a second identity, so it never ships.
foreach ($sparse in @("MICS.Shell.msix", "MICS.Shell.msixbundle")) {
    $stagedSparse = Join-Path $stage $sparse
    if (Test-Path -LiteralPath $stagedSparse) { Remove-Item -LiteralPath $stagedSparse -Force }
}

# The Explorer context-menu handler the manifest registers (D-082/D-083).
# The portable folder may already carry it (make-shell-package.ps1 copies
# it there, with the sparse identity resource embedded - harmless here,
# the package registration is the identity that counts); otherwise take
# the plain cargo build. A package whose manifest names a DLL it does
# not contain registers a menu entry that fails on click, so a missing
# or wrong-architecture handler is a hard failure, not a warning.
$shellDll = Join-Path $stage "mics_shell.dll"
if (-not (Test-Path -LiteralPath $shellDll)) {
    $shellBuild = Join-Path $repo "shell\target\release\mics_shell.dll"
    if (-not (Test-Path -LiteralPath $shellBuild)) {
        throw "mics_shell.dll is in neither '$Source' nor shell\target\release - build it first (cd shell; cargo build --release), the manifest registers it as the Explorer context-menu handler"
    }
    Copy-Item -LiteralPath $shellBuild -Destination $shellDll -Force
    Write-Host "shell handler: $shellBuild"
}
$shellMachine = Get-PeMachine $shellDll
if ($shellMachine -ne $expectedMachine) {
    throw "mics_shell.dll is machine 0x{0:X4}, but -Arch $Arch was requested - build the shell crate for $Arch or pack the matching architecture" -f $shellMachine
}
. (Join-Path $PSScriptRoot "stage-vc-runtime.ps1")
[void](Copy-MicsVcRuntime -Arch $Arch -Destination $stage)
# Final arch sweep over what will actually be packed, runtime included:
# the source check above exempts the restaged DLLs, so this is the check
# that proves the exemption was earned.
foreach ($stagedPe in @(Get-ChildItem -LiteralPath $stage -File | Where-Object { $_.Extension -in @(".exe", ".dll") })) {
    $machine = Get-PeMachine $stagedPe.FullName
    if ($machine -ne $expectedMachine) {
        $actual = switch ($machine) { 0x8664 { "x64" } 0xAA64 { "arm64" } default { "0x{0:X4}" -f $machine } }
        throw "$($stagedPe.Name) staged as $actual, but -Arch $Arch was requested - refusing to pack a mixed-architecture MSIX"
    }
}
$assetsDir = Join-Path $stage "Assets"
New-Item -ItemType Directory -Path $assetsDir -Force | Out-Null

# MSIX logos. Generated from the shipped icon at the sizes the manifest names, so
# the package never depends on files a designer has to remember to export.
Add-Type -AssemblyName System.Drawing
$iconPath = Join-Path $repo "assets\icons\Desktop.png"
if (-not (Test-Path $iconPath)) { throw "assets\icons\Desktop.png is missing - the MSIX needs logo assets" }
$icon = [System.Drawing.Image]::FromFile($iconPath)
try {
    $logos = @(
        @{ Name = "StoreLogo.png";        W = 50;  H = 50  },
        @{ Name = "Square44x44Logo.png";  W = 44;  H = 44  },
        @{ Name = "Square150x150Logo.png"; W = 150; H = 150 },
        @{ Name = "Wide310x150Logo.png";  W = 310; H = 150 }
    )
    foreach ($logo in $logos) {
        $bmp = New-Object System.Drawing.Bitmap($logo.W, $logo.H)
        $g = [System.Drawing.Graphics]::FromImage($bmp)
        try {
            $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $g.PixelOffsetMode = [System.Drawing.Drawing2D.PixelOffsetMode]::HighQuality
            $g.Clear([System.Drawing.Color]::Transparent)
            # Keep the aspect ratio and centre it: the icon is square, and the wide
            # tile is not, so stretching it would look wrong.
            $scale = [Math]::Min($logo.W / $icon.Width, $logo.H / $icon.Height)
            $dw = [int][Math]::Round($icon.Width * $scale)
            $dh = [int][Math]::Round($icon.Height * $scale)
            $dx = [int](($logo.W - $dw) / 2)
            $dy = [int](($logo.H - $dh) / 2)
            $g.DrawImage($icon, $dx, $dy, $dw, $dh)
        } finally { $g.Dispose() }
        $bmp.Save((Join-Path $assetsDir $logo.Name), [System.Drawing.Imaging.ImageFormat]::Png)
        $bmp.Dispose()
    }
} finally { $icon.Dispose() }

# The manifest: tokens are replaced, never shipped. A survivor is a hard failure.
$templatePath = Join-Path $repo "installer\msix\AppxManifest.xml"
$manifest = Get-Content -LiteralPath $templatePath -Raw
$tokens = [ordered]@{
    "__IDENTITY__"                = $Identity
    "__PUBLISHER__"               = $Publisher
    "__VERSION__"                 = $Version
    "__DISPLAY_NAME__"            = $DisplayName
    "__PUBLISHER_DISPLAY_NAME__"  = $PublisherDisplayName
    "__DESCRIPTION__"             = $Description
    "__ARCH__"                    = $Arch
}
foreach ($key in $tokens.Keys) { $manifest = $manifest.Replace($key, (ConvertTo-XmlText $tokens[$key])) }
if ($manifest -match '__[A-Z][A-Z_]*__') { throw "The manifest still contains an unreplaced token: $($Matches[0])" }

# -ServiceMode None produces the other shape of the same product: a package that
# declares no service, and therefore needs neither restricted capability and no
# administrator to install (measured: 0x80073D28 applies to any package that
# declares a service). The trade-off is stated where it matters rather than
# discovered later: with no packaged service the app has no privileged half of its
# own, so the firewall/hosts/hardening features only work if a helper is already
# installed - by the NSIS installer, or by `mics-engine.exe install-helper` with one
# UAC prompt - and the app has to say so instead of failing silently.
if ($ServiceMode -eq "None") {
    # Only the service declaration goes. The Explorer context-menu
    # extensions (comServer + fileExplorerContextMenus, D-083) are not
    # privileged and stay in both shapes - stripping the whole
    # <Extensions> block, as this once did, would silently drop them.
    $manifest = [regex]::Replace($manifest, '(?s)\s*<desktop6:Extension.*?</desktop6:Extension>', '')
    $manifest = [regex]::Replace($manifest, '\s*<rescap:Capability Name="packagedServices" />', '')
    $manifest = [regex]::Replace($manifest, '\s*<rescap:Capability Name="localSystemServices" />', '')
    # Assert on elements, not on the text: the manifest's own header comment names
    # these declarations, and a substring check would trip on its own explanation.
    foreach ($forbidden in @('<desktop6:Extension', '<desktop6:Service', '<rescap:Capability Name="packagedServices"', '<rescap:Capability Name="localSystemServices"')) {
        if ($manifest -match [regex]::Escape($forbidden)) { throw "ServiceMode None left '$forbidden' in the manifest" }
    }
    if ($manifest -notmatch 'Name="runFullTrust"') { throw "ServiceMode None removed runFullTrust, which a packaged Win32 app still needs" }
}
foreach ($required in @('<com:Extension Category="windows.comServer"', '<desktop4:Extension Category="windows.fileExplorerContextMenus"', 'Path="mics_shell.dll"')) {
    if ($manifest -notmatch [regex]::Escape($required)) { throw "The manifest lost '$required' - the Explorer context menu would register nothing" }
}
$manifestPath = Join-Path $stage "AppxManifest.xml"
[IO.File]::WriteAllText($manifestPath, $manifest, (New-Object System.Text.UTF8Encoding($false)))

$fileCount = (Get-ChildItem $stage -Recurse -File).Count
Write-Host "staged $fileCount files in $([int]$sw.Elapsed.TotalSeconds) s"

# --- pack ---------------------------------------------------------------------

if (Test-Path -LiteralPath $Out) { Remove-Item -LiteralPath $Out -Force }
Write-Host "packing: $(Split-Path $makeappx.FullName -Parent | Split-Path -Parent | Split-Path -Leaf) makeappx pack"
$packSw = [Diagnostics.Stopwatch]::StartNew()
& $makeappx.FullName pack /o /d $stage /p $Out
if ($LASTEXITCODE -ne 0) { throw "makeappx pack failed with exit code $LASTEXITCODE" }
$packSw.Stop()

$hash = (Get-FileHash -LiteralPath $Out -Algorithm SHA256).Hash
$sizeMb = [Math]::Round((Get-Item $Out).Length / 1MB, 2)
Write-Host ""
Write-Host ("package : {0}" -f $Out)
Write-Host ("size    : {0} MB" -f $sizeMb)
Write-Host ("sha256  : {0}" -f $hash)
Write-Host ("packed  : {0:N1} s for {1} files" -f $packSw.Elapsed.TotalSeconds, $fileCount)
Write-Host ("service : {0}" -f $(if ($ServiceMode -eq "Packaged") { "MICSHelper declared as a packaged service (LocalSystem, auto) - the install needs an administrator" } else { "none declared - the install needs no administrator, and privileged features need a helper installed separately" }))

# --- sign ---------------------------------------------------------------------

$signerSubject = $null
if ($SelfSigned -or $Thumbprint) {
    $signtool = Find-SdkTool "signtool.exe"
    if (-not $signtool) { throw "signtool.exe not found under C:\Program Files (x86)\Windows Kits\10\bin" }
    if ($SelfSigned) {
        $pfx = Join-Path $env:TEMP "mics-signing\codesign.pfx"
        $passFile = Join-Path $env:TEMP "mics-signing\codesign.pass"
        if (-not (Test-Path $pfx) -or -not (Test-Path $passFile)) { throw "The self-signed PFX is gone from $env:TEMP\mics-signing - run scripts\sign.ps1 -SelfSigned once to recreate it" }
        $pfxPassword = (Get-Content -LiteralPath $passFile -Raw).Trim()
        & $signtool.FullName sign /fd SHA256 /f $pfx /p $pfxPassword $Out
    } else {
        & $signtool.FullName sign /fd SHA256 /sha1 $Thumbprint $Out
    }
    if ($LASTEXITCODE -ne 0) { throw "signtool sign failed with exit code $LASTEXITCODE" }
    $sig = Get-AuthenticodeSignature -LiteralPath $Out
    Write-Host ("signature: {0} - {1}" -f $sig.Status, $sig.SignerCertificate.Subject)
    if (-not $sig.SignerCertificate) { throw "The package has no signer certificate after signing" }
    # MSIX only installs when the certificate is trusted for the package's
    # publisher; say so instead of letting Add-AppxPackage fail with 0x800B0109.
    $trusted = Get-ChildItem "Cert:\CurrentUser\TrustedPeople" | Where-Object { $_.Thumbprint -eq $sig.SignerCertificate.Thumbprint }
    Write-Host ("trusted for install (CurrentUser\TrustedPeople): {0}" -f [bool]$trusted)
} else {
    Write-Host "signature: none (packed only) - Windows will refuse to install an unsigned MSIX"
}

# --- install (optional, and the only part that touches the machine) ------------

if ($Install) {
    if (-not $SelfSigned -and -not $Thumbprint) { throw "-Install needs a signed package (-SelfSigned or -Thumbprint)" }
    Write-Host ""
    Write-Host "installing $Out ..."
    $installSw = [Diagnostics.Stopwatch]::StartNew()
    try {
        Add-AppxPackage -Path $Out -ErrorAction Stop
        $installSw.Stop()
        $pkg = Get-AppxPackage -Name $Identity
        Write-Host ("install  : OK in {0:N1} s" -f $installSw.Elapsed.TotalSeconds)
        Write-Host ("package  : {0} {1} -> {2}" -f $pkg.Name, $pkg.Version, $pkg.InstallLocation)
        $svc = Get-Service -Name "MICSHelper" -ErrorAction SilentlyContinue
        Write-Host ("service  : {0}" -f $(if ($svc) { "$($svc.Status) - $($svc.StartType)" } else { "MICSHelper NOT created" }))
        Write-Host ""
        Write-Host "Remove it with:  Remove-AppxPackage -Package $($pkg.PackageFullName)"
    } catch {
        $installSw.Stop()
        Write-Host ("install  : FAILED in {0:N1} s - {1}" -f $installSw.Elapsed.TotalSeconds, $_.Exception.Message)
        throw
    }
}

Write-Host ""
Write-Host "Not answered by this script: whether the packaged service can actually write the"
Write-Host "real hosts file and add a firewall rule, and whether Microsoft grants the two"
Write-Host "restricted capabilities in certification. The documented container model says the"
Write-Host "first should work (system-location writes are blocked for AppContainer apps, not"
Write-Host "for a full-trust package) and the second cannot be tested from here at all -"
Write-Host "see docs/SIGNING.md section 3 for what was measured, what is documented, and the"
Write-Host "one elevated test that settles the rest."