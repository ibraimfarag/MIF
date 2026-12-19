param([Parameter(Mandatory=$true)][string]$Path,[ValidateSet('x86','x64','arm64')][string]$Arch)
$bytes=[IO.File]::ReadAllBytes((Resolve-Path $Path))
if($bytes.Length -lt 0x40 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A){throw "'$Path' is not a PE executable"}
$pe=[BitConverter]::ToInt32($bytes,0x3c)
if($pe -lt 0 -or $pe + 24 -gt $bytes.Length -or $bytes[$pe] -ne 0x50 -or $bytes[$pe+1] -ne 0x45){throw "'$Path' has no PE header"}
$machine=[BitConverter]::ToUInt16($bytes,$pe+4)
$expected=@{x86=0x14c;x64=0x8664;arm64=0xaa64}[$Arch]
if($machine -ne $expected){throw ("machine {0:X4} != {1:X4}" -f $machine,$expected)}
$opt=$pe+24
if($opt + 52 -gt $bytes.Length){throw "'$Path' has a truncated optional header"}
$magic=[BitConverter]::ToUInt16($bytes,$opt)
if($magic -ne 0x10b -and $magic -ne 0x20b){throw ("'$Path' optional header magic {0:X4} is not PE32/PE32+" -f $magic)}
# MajorSubsystemVersion sits at offset 48 in both PE32 and PE32+ optional headers.
$major=[BitConverter]::ToUInt16($bytes,$opt+48)
$minor=[BitConverter]::ToUInt16($bytes,$opt+50)
[pscustomobject]@{Path=$Path;Arch=$Arch;Machine=('0x{0:X4}' -f $machine);SubsystemVersion="$major.$minor";Size=$bytes.Length;SHA256=(Get-FileHash $Path -Algorithm SHA256).Hash}
