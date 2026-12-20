# CI screenshot probe: launch the real app on the runner's desktop, capture
# the primary screen, and stop the app again. Test-only; the PNG is uploaded
# as a workflow artifact so a human can see the app on that OS.
[CmdletBinding()]
param(
  [Parameter(Mandatory = $true)][string]$Exe,
  [Parameter(Mandatory = $true)][string]$Out,
  [int]$WaitSeconds = 14
)
$ErrorActionPreference = 'Stop'
$dir = Split-Path -Parent $Out
if ($dir) { New-Item -ItemType Directory -Force $dir | Out-Null }
$os = Get-CimInstance Win32_OperatingSystem
"$($os.Caption) $($os.Version) build $($os.BuildNumber) $($os.OSArchitecture)" |
  Out-File (Join-Path $dir 'os.txt') -Encoding utf8

$env:MICS_NO_GUARD = '1'
$env:MICS_NO_AUTO_RESUME = '1'
$proc = Start-Process -FilePath $Exe -PassThru
try {
  Start-Sleep -Seconds $WaitSeconds
  if ($proc.HasExited) { throw "app exited early with $($proc.ExitCode)" }
  Add-Type -AssemblyName System.Windows.Forms
  Add-Type -AssemblyName System.Drawing
  $bounds = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
  $bmp = New-Object System.Drawing.Bitmap $bounds.Width, $bounds.Height
  $gfx = [System.Drawing.Graphics]::FromImage($bmp)
  $gfx.CopyFromScreen($bounds.Location, [System.Drawing.Point]::Empty, $bounds.Size)
  $bmp.Save($Out, [System.Drawing.Imaging.ImageFormat]::Png)
  $gfx.Dispose(); $bmp.Dispose()
  if (-not (Test-Path $Out) -or (Get-Item $Out).Length -lt 5000) {
    throw "screenshot missing or suspiciously small: $Out"
  }
  Write-Host "screenshot: $Out ($((Get-Item $Out).Length) bytes) on $($os.Caption)"
} finally {
  if (-not $proc.HasExited) {
    & taskkill.exe /PID $proc.Id /T /F 2>$null | Out-Null
  }
}
