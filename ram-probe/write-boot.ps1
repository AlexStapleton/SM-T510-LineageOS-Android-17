param(
    [Parameter(Mandatory)][string]$Device,
    [Parameter(Mandatory)][string]$Image,
    [Parameter(Mandatory)][string]$ImageSha256,
    [Parameter(Mandatory)][int]$ExpectedCurrentBytes,
    [Parameter(Mandatory)][string]$ExpectedCurrentSha256
)

$ErrorActionPreference = 'Stop'
$block = '/dev/block/mmcblk0p15'
$staged = '/tmp/smt510-ram-probe-boot.img'
$partitionBytes = 33554432
$imagePath = (Resolve-Path -LiteralPath $Image).Path
$bytes = (Get-Item -LiteralPath $imagePath).Length
if ($bytes -le 0 -or $bytes -gt $partitionBytes -or $ExpectedCurrentBytes -le 0 -or $ExpectedCurrentBytes -gt $partitionBytes) {
    throw 'Invalid Boot image size'
}
if ((Get-FileHash -Algorithm SHA256 -LiteralPath $imagePath).Hash -ne $ImageSha256) {
    throw 'Local Boot image checksum mismatch'
}

$info = adb -s $Device shell "getprop ro.twrp.version; readlink -f /dev/block/platform/13500000.dwmmc0/by-name/boot; blockdev --getsize64 $block; head -c $ExpectedCurrentBytes $block | sha256sum"
if ($LASTEXITCODE -ne 0 -or $info.Count -ne 4 -or $info[0].Trim() -ne '3.7.1_12' -or
    $info[1].Trim() -ne $block -or $info[2].Trim() -ne "$partitionBytes" -or
    ($info[3] -split '\s+')[0] -ne $ExpectedCurrentSha256) {
    throw "Recovery, partition or current image guard did not match: $info"
}
adb -s $Device push $imagePath $staged
if ($LASTEXITCODE -ne 0) { throw 'Transfer to TWRP failed' }
$remoteHash = adb -s $Device shell "sha256sum $staged"
if ($LASTEXITCODE -ne 0 -or ($remoteHash -split '\s+')[0] -ne $ImageSha256) { throw 'Staged image checksum mismatch' }
adb -s $Device shell "dd if=$staged of=$block bs=1048576 conv=fsync"
if ($LASTEXITCODE -ne 0) { throw 'Boot write failed. The tablet remains in TWRP.' }
$readback = adb -s $Device shell "head -c $bytes $block | sha256sum"
if ($LASTEXITCODE -ne 0 -or ($readback -split '\s+')[0] -ne $ImageSha256) { throw 'Boot readback mismatch. The tablet remains in TWRP.' }
adb -s $Device shell "rm -f $staged"
"Verified $bytes bytes on Boot. SHA-256 $ImageSha256"
