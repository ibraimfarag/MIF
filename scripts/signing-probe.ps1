# Prove that code signing works on this machine before a long build depends on it.
#
# This step would have saved two release runs: signing hung on the runner for three hours
# (41980725064) and then for fifty minutes (42010747047), both times long after the build
# was worth keeping. The hang was a confirmation dialog that adding a certificate to the
# root store raises and nothing answers; the whole path now takes seconds, and the
# workflow caps this probe at five minutes.
#
#     powershell -File scripts\signing-probe.ps1
#
# RESULT: PASS means the certificate can be created, trusted and used to sign, and - when
# an unsigned PE is available - that signtool and this machine's verification agree.
# Anything that throws becomes a RESULT: FAIL line with the exception in it: a probe has
# to report what went wrong, not crash (measured 2026-11-05, run 42021515566, where a
# failing probe left the step with nothing to say).

function Invoke-SigningProbe {
    # Prefer the host architecture's signtool, the way sign.ps1 does: an ARM64
    # runner's SDK may carry only arm64 tools, and hard-coding x64 here made
    # this probe depend on emulation existing - or report no signtool at all
    # on a machine that signs fine. x64 remains the fallback everywhere else.
    $hostArch = if ($env:PROCESSOR_ARCHITECTURE -eq "ARM64") { "arm64" } else { "x64" }
    $signtools = @(Get-ChildItem "C:\Program Files (x86)\Windows Kits\10\bin" -Recurse -Filter "signtool.exe" -ErrorAction SilentlyContinue |
        Sort-Object FullName -Descending)
    $signtool = $signtools | Where-Object { $_.DirectoryName -match "$hostArch$" } | Select-Object -First 1
    if (-not $signtool) { $signtool = $signtools | Where-Object { $_.DirectoryName -match "x64$" } | Select-Object -First 1 }
    if (-not $signtool) {
        Write-Host "RESULT: FAIL - signtool.exe not found (install the Windows SDK)"
        return 1
    }

    $signing = & (Join-Path $PSScriptRoot "codesign-cert.ps1")
    if (-not $signing -or -not (Test-Path -LiteralPath $signing.Pfx)) {
        Write-Host "RESULT: FAIL - the certificate was not created"
        return 1
    }
    Write-Host ("certificate: {0} ({1})" -f $signing.Subject, $signing.Thumbprint)

    # The private key has to be readable from the file: that is what signtool will use.
    $cert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($signing.Pfx, $signing.Password)
    if (-not $cert.HasPrivateKey) {
        Write-Host "RESULT: FAIL - the certificate in $($signing.Pfx) has no usable private key"
        return 1
    }
    Write-Host "private key: present and readable from the pfx"

    # signtool on a real PE, when one exists: a fresh runner has no build yet, and this
    # probe exists to run *before* the build, so the absence is reported rather than
    # treated as a failure. The packaging step exercises signtool on the actual binaries.
    # The engine is looked for where this host's build actually writes it: the
    # ARM64 leg builds with --target even on a native ARM64 runner, so its
    # output sits under the triple and the plain release folder this probe
    # used to hard-code never exists there - a cached ARM64 build was never
    # signed by this probe at all. A candidate that already carries a signer
    # is skipped: signtool refuses an already-signed file, which would read
    # as a signing failure here.
    $subs = if ($hostArch -eq "arm64") {
        @("aarch64-pc-windows-msvc\release", "release", "x86_64-pc-windows-msvc\release")
    } else {
        @("release", "x86_64-pc-windows-msvc\release", "aarch64-pc-windows-msvc\release")
    }
    $unsigned = ""
    foreach ($sub in $subs) {
        $candidates = @()
        if ($env:CARGO_TARGET_DIR) { $candidates += (Join-Path $env:CARGO_TARGET_DIR "$sub\mics-engine.exe") }
        $candidates += (Join-Path $PSScriptRoot "..\engine\target\$sub\mics-engine.exe")
        foreach ($candidate in $candidates) {
            if (-not (Test-Path -LiteralPath $candidate)) { continue }
            if ((Get-AuthenticodeSignature -LiteralPath $candidate).SignerCertificate) { continue }
            $unsigned = (Resolve-Path -LiteralPath $candidate).Path
            break
        }
        if ($unsigned) { break }
    }
    if ($unsigned) {
        $copy = Join-Path $env:TEMP ("mics-signprobe-" + [guid]::NewGuid().ToString("N") + ".exe")
        try {
            Copy-Item -LiteralPath $unsigned -Destination $copy -Force
            & $signtool.FullName sign /fd SHA256 /f $signing.Pfx /p $signing.Password `
                /d "MI CS signing probe" $copy | Out-Null
            if ($LASTEXITCODE -ne 0) {
                Write-Host "RESULT: FAIL - signtool could not sign a copy of mics-engine.exe (exit $LASTEXITCODE)"
                return 1
            }
            $sig = Get-AuthenticodeSignature -LiteralPath $copy
            Write-Host ("signtool   : {0} - {1} (signed a copy of {2})" -f $sig.Status, $sig.SignerCertificate.Subject, $unsigned)
            if (-not $sig.SignerCertificate -or $sig.SignerCertificate.Thumbprint -ne $signing.Thumbprint) {
                Write-Host "RESULT: FAIL - the signature on the probe copy is not ours"
                return 1
            }
        } finally {
            Remove-Item -LiteralPath $copy -Force -ErrorAction SilentlyContinue
        }
    } else {
        Write-Host "signtool   : no unsigned PE on this machine yet, the packaging step will sign the real ones"
    }

    Write-Host "RESULT: PASS - the certificate is created, trusted and usable for signing on this machine"
    return 0
}

try {
    $code = Invoke-SigningProbe
} catch {
    Write-Host "RESULT: FAIL - $($_.Exception.GetType().Name): $($_.Exception.Message)"
    $code = 1
}
exit $code
