# Shared signing-identity resolution for the packaging scripts.
#
# make-release.ps1 resolves the release identity for the portable binaries;
# the installer, launcher and legacy setup are separate artifacts built by
# separate scripts, and they shipped unsigned because none of those scripts
# had an identity to sign with. This file is the one place the order is
# written for them, mirroring make-release.ps1:
#
#   1. MICS_CERT_THUMBPRINT  a certificate already in a store (token/agent)
#   2. MICS_PFX_B64 + MICS_PFX_PASSWORD   the CA certificate as CI secrets
#   3. MICS_PFX_PATH + MICS_PFX_PASSWORD  the CA certificate as a file
#   4. the self-signed development certificate (sign.ps1 -SelfSigned)
#
# Dot-source it, then:
#   $identity = Get-MicsSigningIdentity
#   try { & scripts\sign.ps1 @($identity.Args) -Files $exe } finally {
#     Remove-MicsSigningIdentity $identity }
#
# ASCII only on purpose: Windows PowerShell 5.1 decodes .ps1 files as ANSI.

function Get-MicsSigningIdentity {
    if ($env:MICS_CERT_THUMBPRINT) {
        return [pscustomobject]@{
            Args = @("-Thumbprint", $env:MICS_CERT_THUMBPRINT)
            Description = "the certificate MICS_CERT_THUMBPRINT names"
            TempPfx = $null
        }
    }
    if ($env:MICS_PFX_B64) {
        if (-not $env:MICS_PFX_PASSWORD) { throw "MICS_PFX_B64 is set but MICS_PFX_PASSWORD is not" }
        $temp = Join-Path ([IO.Path]::GetTempPath()) ("mics-sign-" + [guid]::NewGuid().ToString("N") + ".pfx")
        [IO.File]::WriteAllBytes($temp, [Convert]::FromBase64String($env:MICS_PFX_B64))
        return [pscustomobject]@{
            Args = @("-PfxPath", $temp, "-PfxPassword", $env:MICS_PFX_PASSWORD)
            Description = "the CA certificate in MICS_PFX_B64"
            TempPfx = $temp
        }
    }
    if ($env:MICS_PFX_PATH) {
        if (-not $env:MICS_PFX_PASSWORD) { throw "MICS_PFX_PATH is set but MICS_PFX_PASSWORD is not" }
        return [pscustomobject]@{
            Args = @("-PfxPath", (Resolve-Path -LiteralPath $env:MICS_PFX_PATH).Path, "-PfxPassword", $env:MICS_PFX_PASSWORD)
            Description = "the CA certificate at $($env:MICS_PFX_PATH)"
            TempPfx = $null
        }
    }
    return [pscustomobject]@{
        Args = @("-SelfSigned")
        Description = "the self-signed development certificate (no CA certificate configured)"
        TempPfx = $null
    }
}

function Remove-MicsSigningIdentity($identity) {
    if ($identity -and $identity.TempPfx) {
        Remove-Item -LiteralPath $identity.TempPfx -Force -ErrorAction SilentlyContinue
    }
}

# Sign PE files with the resolved identity, through sign.ps1 -Files, and
# fail the caller if any file does not come back signed.
function Invoke-MicsSignFiles([string[]]$Files, [string]$ScriptRoot) {
    $identity = Get-MicsSigningIdentity
    Write-Host "signing $($Files -join ', ') with $($identity.Description)"
    try {
        # One file per invocation: this crosses a powershell.exe command
        # line, where a second -Files value binds positionally to the
        # next sign.ps1 parameter instead of joining the array (measured:
        # "-PfxPath, -Thumbprint" from two files and one identity).
        foreach ($file in $Files) {
            & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $ScriptRoot "sign.ps1") @($identity.Args) -Files $file
            if ($LASTEXITCODE -ne 0) { throw "signing failed for $file (exit $LASTEXITCODE)" }
        }
    } finally {
        Remove-MicsSigningIdentity $identity
    }
}
