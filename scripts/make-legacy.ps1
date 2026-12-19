param([ValidateSet('x86','x64')][string]$Arch='x86',[string]$Version='0.2.0')
$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
$target=if($Arch -eq 'x86'){'i686-win7-windows-msvc'}else{'x86_64-win7-windows-msvc'}
$env:YRX_REGENERATE_MODULES_RS='false'
cargo +nightly build --release --manifest-path "$root\engine\Cargo.toml" -Z build-std=std,panic_abort --target $target
if($LASTEXITCODE){throw 'engine build failed'}
& "$root\legacy\build.ps1" -Arch $Arch
if($LASTEXITCODE){throw 'legacy UI build failed'}
$stage="$root\dist\MICS-legacy-$Arch"
if(Test-Path $stage){Remove-Item $stage -Recurse -Force}
New-Item -ItemType Directory -Force $stage|Out-Null
Copy-Item "$root\engine\target\$target\release\mics-engine.exe" $stage
Copy-Item "$root\legacy\bin\$Arch\MICS-Legacy.exe" $stage
if(Test-Path "$root\rules"){Copy-Item "$root\rules" $stage -Recurse}
$zip="$root\dist\MICS-legacy-$Version-windows7-$Arch-portable.zip"
if(Test-Path $zip){Remove-Item $zip -Force}
Compress-Archive "$stage\*" $zip
$nsis=Get-ChildItem "$env:LOCALAPPDATA\mics-tools" -Recurse -Filter makensis.exe -ErrorAction SilentlyContinue|Select-Object -First 1
if(-not $nsis){$nsis=Get-Command makensis -ErrorAction SilentlyContinue}
if($nsis){
 $exe=if($nsis.Path){$nsis.Path}else{$nsis.FullName}
 & $exe "/DARCH=$Arch" "/DVERSION=$Version" "/DSTAGE=$stage" "$root\installer\legacy.nsi"
 if($LASTEXITCODE){throw 'NSIS failed'}
} else { Write-Warning 'makensis not found; portable only' }
Get-FileHash $zip -Algorithm SHA256
