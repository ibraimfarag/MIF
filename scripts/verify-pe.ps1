param([Parameter(Mandatory=$true)][string]$Path,[ValidateSet('x86','x64','arm64')][string]$Arch)
$bytes=[IO.File]::ReadAllBytes((Resolve-Path $Path))
$pe=[BitConverter]::ToInt32($bytes,0x3c)
$machine=[BitConverter]::ToUInt16($bytes,$pe+4)
$expected=@{x86=0x14c;x64=0x8664;arm64=0xaa64}[$Arch]
if($machine -ne $expected){throw ("machine {0:X4} != {1:X4}" -f $machine,$expected)}
$opt=$pe+24
$magic=[BitConverter]::ToUInt16($bytes,$opt)
$subOff=if($magic -eq 0x20b){48}else{48}
$major=[BitConverter]::ToUInt16($bytes,$opt+$subOff)
$minor=[BitConverter]::ToUInt16($bytes,$opt+$subOff+2)
[pscustomobject]@{Path=$Path;Arch=$Arch;Machine=('0x{0:X4}' -f $machine);SubsystemVersion="$major.$minor";Size=$bytes.Length;SHA256=(Get-FileHash $Path -Algorithm SHA256).Hash}
