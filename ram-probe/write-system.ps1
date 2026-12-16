param(
    [Parameter(Mandatory)][string]$Device,
    [Parameter(Mandatory)][string]$Image,
    [Parameter(Mandatory)][ValidatePattern('^[a-fA-F0-9]{64}$')][string]$ImageSha256,
    [Parameter(Mandatory)][ValidatePattern('^[a-fA-F0-9]{64}$')][string]$ExpectedCurrentSha256,
    [switch]$VerifyOnly
)

$ErrorActionPreference = 'Stop'
$adb = (Get-Command adb).Source
$block = '/dev/block/mmcblk0p25'
$bytes = 3196059648
$imagePath = (Resolve-Path -LiteralPath $Image).Path
if ((Get-Item -LiteralPath $imagePath).Length -ne $bytes -or
    (Get-FileHash -LiteralPath $imagePath -Algorithm SHA256).Hash -ne $ImageSha256) {
    throw 'System image size or SHA-256 did not match'
}

$check = 'test "$(getprop ro.product.model)" = SM-T510 && test "$(getprop ro.twrp.version)" = 3.7.1_12 && test "$(readlink -f /dev/block/platform/13500000.dwmmc0/by-name/system)" = /dev/block/mmcblk0p25 && test "$(blockdev --getsize64 /dev/block/mmcblk0p25)" = 3196059648 && ! grep -Eq "(/dev/block/mmcblk0p25|/by-name/system) " /proc/mounts'
$current = & $adb -s $Device shell "$check && sha256sum $block"
if ($LASTEXITCODE -ne 0 -or ($current -split '\s+')[0] -ne $ExpectedCurrentSha256) {
    throw 'Recovery, System partition, mount state, or current System hash did not match'
}
if ($VerifyOnly) {
    'Verified the image and the current System partition.'
    return
}

# Stage one chunk at a time. Recovery's /tmp cannot hold the entire image.
$remote = (& $adb -s $Device shell 'mktemp /tmp/smt510-system.XXXXXXXX').Trim()
if ($LASTEXITCODE -ne 0 -or $remote -notmatch '^/tmp/smt510-system\.[A-Za-z0-9]+$') {
    throw 'Could not allocate a temporary file in Team Win'
}
$local = [IO.Path]::GetTempFileName()
$chunkBytes = 256MB
$buffer = [byte[]]::new(4MB)
$file = [IO.File]::OpenRead($imagePath)
try {
    while ($file.Position -lt $bytes) {
        $seek = [long]($file.Position / 1MB)
        $remaining = [Math]::Min([long]$chunkBytes, [long]($bytes - $file.Position))
        $chunk = [IO.File]::Create($local)
        try {
            while ($remaining -gt 0) {
                $count = [int][Math]::Min([long]$buffer.Length, $remaining)
                $file.ReadExactly($buffer, 0, $count)
                $chunk.Write($buffer, 0, $count)
                $remaining -= $count
            }
        } finally {
            $chunk.Dispose()
        }
        $chunkHash = (Get-FileHash -LiteralPath $local -Algorithm SHA256).Hash
        & $adb -s $Device push $local $remote
        if ($LASTEXITCODE -ne 0) { throw 'System chunk transfer failed' }
        $remoteHash = & $adb -s $Device shell "sha256sum $remote"
        if ($LASTEXITCODE -ne 0 -or ($remoteHash -split '\s+')[0] -ne $chunkHash) {
            throw "System chunk at $seek MiB failed its staging hash"
        }
        & $adb -s $Device shell "$check && dd if=$remote of=$block bs=1048576 seek=$seek conv=notrunc,fsync status=none"
        if ($LASTEXITCODE -ne 0) { throw "System write failed at $seek MiB" }
        "Wrote $($file.Position) of $bytes bytes on System."
    }
} finally {
    $file.Dispose()
    Remove-Item -LiteralPath $local
    & $adb -s $Device shell "rm -f $remote"
}

$readback = & $adb -s $Device shell "sha256sum $block"
if ($LASTEXITCODE -ne 0 -or ($readback -split '\s+')[0] -ne $ImageSha256) {
    throw 'System readback did not match. Restore System from Team Win before testing a boot.'
}
"Verified $bytes bytes on System. SHA-256 $ImageSha256"
