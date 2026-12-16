param(
    [Parameter(Mandatory)][string]$RunDirectory,
    [switch]$RecoveryAfterProbe,
    [switch]$BatteryTelemetry,
    [ValidateSet('Start', 'StartCableComparison', 'Read')][string]$ThermistorTelemetry,
    [ValidateSet('Start', 'Rearm', 'Read', 'StartTrace', 'StartExtendedTrace', 'ReadTrace',
        'RearmEdge', 'StartEdgeTrace', 'ReadEdgeTrace', 'StartCombinedCable',
        'ReadCombinedCable', 'ReadCombinedIdle')][string]$ChargerStatus,
    [ValidateRange(-1, 7)][int]$IdleCpu = -1,
    [ValidateRange(-1, 7)][int]$IdleSource = -1,
    [ValidateRange(2, 250)][int]$IdleGapMs = 125,
    [switch]$WakeSnapshot,
    [switch]$AndroidRootCheck,
    [switch]$AndroidInitCheck,
    [switch]$AndroidPolicyInventory,
    [switch]$AndroidPolicyPreviousBoot,
    [switch]$PolicyConsole,
    [switch]$RealInitDomain,
    [switch]$AndroidServices,
    [switch]$AndroidHealth,
    [switch]$CameraInput,
    [switch]$DrmPattern,
    [switch]$TrustonicProbe,
    [switch]$KbaseProbe,
    [ValidateRange(30, 1100)][int]$TimeoutSeconds = 300
)

$ErrorActionPreference = 'Stop'
if ($TrustonicProbe -and !$AndroidServices) { throw 'The Trustonic probe requires AndroidServices mode' }
if ($AndroidHealth -and !$AndroidServices) { throw 'The Android health probe requires AndroidServices mode' }
if ($CameraInput -and !$AndroidServices) { throw 'The camera and input inventory requires AndroidServices mode' }
if ($KbaseProbe -and $AndroidServices) { throw 'Run the Mali inventory separately from Android startup' }
Add-Type -AssemblyName System.IO.Ports
$portLog = Join-Path $RunDirectory 'usb-port-observations.log'
$serialLog = Join-Path $RunDirectory 'probe-serial.log'
$deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
$port = $null

do {
    $device = Get-PnpDevice -PresentOnly -Class Ports -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceId -match '^USB\\VID_0525&PID_A4A7' -and $_.FriendlyName -match '\(COM\d+\)' } |
        Select-Object -First 1
    if ($device -and $device.FriendlyName -match '\((COM\d+)\)') {
        $port = $Matches[1]
        break
    }
    '{0:o} No probe CDC ACM serial port' -f [DateTime]::UtcNow | Add-Content -LiteralPath $portLog
    Start-Sleep -Seconds 2
} until ([DateTime]::UtcNow -ge $deadline)

if (-not $port) { throw 'Probe CDC ACM serial port did not appear in five minutes' }
'{0:o} Probe CDC ACM serial port {1}' -f [DateTime]::UtcNow, $port | Add-Content -LiteralPath $portLog
$serial = [System.IO.Ports.SerialPort]::new($port, 115200)
$serial.DtrEnable = $true
$serial.WriteTimeout = 3000
$serial.Open()
try {
    $command = 'printf "\n=== probe begin ===\n"; uname -a; cat /proc/meminfo /proc/partitions /proc/mounts; for f in /sys/class/thermal/thermal_zone*/temp; do test ! -r "$f" || { printf "%s " "$f"; cat "$f"; }; done; if test -b /dev/mmcblk0p16; then cat /sys/class/block/mmcblk0p16/start; blockdev --getro /dev/mmcblk0; blockdev --getro /dev/mmcblk0p16; if test "$(cat /sys/class/block/mmcblk0p16/start)" = 292864 && test "$(blockdev --getro /dev/mmcblk0p16)" = 1; then head -c 65536 /dev/mmcblk0p16 | sha256sum; fi; fi; '
    if ($BatteryTelemetry) {
        $battery = @'
printf "\n=== battery telemetry (USB connected) ===\n";
gauge=/sys/class/power_supply/s2mu005-fg;
if test -d "$gauge"; then
    printf 'Gauge driver: '; readlink -f "$gauge/device/driver";
    for sample in 1 2 3; do
        printf 'Sample %s at uptime ' "$sample"; cat /proc/uptime;
        for field in voltage_now current_now capacity; do
            printf '%s=' "$field"; cat "$gauge/$field" || echo read-failed;
        done;
        test "$sample" = 3 || sleep 2;
    done;
else echo 'Fuel gauge missing'; fi;
'@
        $command += ($battery -replace '\r?\n\s*', ' ') + ' '
    }
    if ($ThermistorTelemetry -eq 'Read') {
        $thermistor = @'
printf "\n=== pack thermistor ===\n";
if test "$(uname -r)" = 6.18.66-t510-thermistor; then
    /bin/thermistor-sample;
    for f in /thermistor-series.log /power-events.log /cable-series.log; do
        test ! -r "$f" || { echo "$f"; cat "$f"; };
    done;
else echo 'Unexpected kernel for pack thermistor'; fi;
'@
        $command += ($thermistor -replace '\r?\n\s*', ' ') + ' '
    }
    if ($ThermistorTelemetry -eq 'Start') {
        $startLoggers = @'
if test "$(uname -r)" = 6.18.66-t510-thermistor; then
    for event in /sys/class/input/event*; do
        if test "$(cat "$event/device/name" 2>/dev/null)" = gpio-keys; then
            /bin/setsid /bin/sh -c 'trap "" HUP; exec /bin/watch-power "$1"' sh "/dev/input/${event##*/}" </dev/null >/power-events.log 2>&1 &
            break;
        fi;
    done;
    /bin/setsid /bin/sh -c 'trap "" HUP; exec /bin/thermistor-sample --series' </dev/null >/thermistor-series.log 2>&1 &
    sleep 1;
    cat /power-events.log /thermistor-series.log;
fi;
'@
        # BusyBox's interactive serial shell can truncate long input lines.
        $command = ($startLoggers -replace '\r?\n\s*', ' ') + ' '
    }
    if ($ThermistorTelemetry -eq 'StartCableComparison') {
        $cableComparison = @'
if test "$(uname -r)" = 6.18.66-t510-thermistor; then
    /bin/setsid /bin/sh -c 'trap "" HUP; for series in 1 2 3 4; do /bin/thermistor-sample --series || exit; sleep 3; done' </dev/null >/cable-series.log 2>&1 &
    sleep 1;
    cat /cable-series.log;
fi;
'@
        $command = ($cableComparison -replace '\r?\n\s*', ' ') + ' '
    }
    if ($ChargerStatus -eq 'Read') {
        $command += 'cat /charger-startup.log; /bin/charger-snapshot; /bin/thermistor-sample; if test -r /charger-series.log; then cat /charger-series.log; fi; '
    }
    if ($ChargerStatus -eq 'Start') {
        $command = '/bin/setsid /bin/sh -c ''trap "" HUP; for series in 1 2 3; do for sample in 1 2 3 4 5 6 7 8 9 10; do /bin/charger-snapshot; /bin/thermistor-sample; sleep 4; done; done'' </dev/null >/charger-series.log 2>&1 & sleep 1; head -n 3 /charger-series.log; '
    }
    if ($ChargerStatus -eq 'StartTrace') {
        $command = '/bin/setsid /bin/sh -c ''trap "" HUP; exec /bin/charger-trace'' </dev/null >/charger-trace.log 2>&1 & sleep 1; head -n 5 /charger-trace.log; '
    }
    if ($ChargerStatus -eq 'StartExtendedTrace') {
        $command = '/bin/setsid /bin/sh -c ''trap "" HUP; for capture in 1 2 3; do /bin/charger-trace || exit; done'' </dev/null >/charger-trace.log 2>&1 & sleep 1; head -n 5 /charger-trace.log; '
    }
    if ($ChargerStatus -eq 'ReadTrace') {
        $command = 'cat /charger-startup.log /charger-trace.log; /bin/charger-snapshot; /bin/thermistor-sample; cat /proc/interrupts; if test -x /bin/power-snapshot; then /bin/power-snapshot; fi; '
    }
    if ($ChargerStatus -eq 'RearmEdge') {
        $command = @'
d=/sys/bus/i2c/drivers/s2mu005-t510-inhibit;
if test "$(uname -r)" = 6.18.66-t510-charger-typec-irq-edge && test -L "$d/1-003d" && grep -qx "charger trace complete" /charger-trace.log;
then if echo 1-003d >"$d/unbind" && echo 1-003d >"$d/bind" && /bin/charger-snapshot; then echo "Rearm check complete"; else echo "Rearm check failed"; fi;
else echo "Rearm guard did not match"; fi;
'@
        $command = ($command -replace '\r?\n\s*', ' ') + ' '
    }
    if ($ChargerStatus -eq 'StartEdgeTrace') {
        $command = @'
if test "$(uname -r)" != 6.18.66-t510-charger-typec-irq-edge; then echo "Wrong kernel for edge trace";
elif test -e /charger-trace.log && ! grep -q "^charger trace complete$" /charger-trace.log; then echo "Wait for the normal trace to finish";
elif test -e /charger-edge.log && ! grep -q "^charger_edge complete" /charger-edge.log; then echo "Edge trace already started";
else /bin/setsid /bin/sh -c 'trap "" HUP; exec /bin/charger-trace edge' </dev/null >/charger-edge.log 2>&1 & sleep 1; head -n 3 /charger-edge.log; fi;
'@
        $command = ($command -replace '\r?\n\s*', ' ') + ' '
    }
    if ($ChargerStatus -eq 'ReadEdgeTrace') {
        $command = 'cat /charger-edge.log; grep -E "s2mu005-inhibit|s2mm005-observe" /proc/interrupts; /bin/power-snapshot; dmesg | grep -E "typec (startup|irq)|charger_vbus"; '
    }
    if ($ChargerStatus -eq 'StartCombinedCable') {
        $command = @'
if test "$(uname -r)" = 6.18.66-t510-charger-typec-cpu-idle && test "$(cat /sys/bus/platform/devices/cpu-idle-test/arm_cpu)" = -1;
then echo ack >/sys/bus/i2c/devices/2-0033/typec_ack_check;
/bin/setsid /bin/sh -c 'trap "" HUP; exec /bin/charger-trace cable' </dev/null >/combined-cable.log 2>&1 & sleep 1; head -n 6 /combined-cable.log;
else echo "Combined capture guard did not match"; fi;
'@
        $command = ($command -replace '\r?\n\s*', ' ') + ' '
    }
    if ($ChargerStatus -eq 'ReadCombinedCable') {
        $command = @'
if test "$(uname -r)" = 6.18.66-t510-charger-typec-cpu-idle;
then echo ack >/sys/bus/i2c/devices/2-0033/typec_ack_check;
cat /combined-cable.log; /bin/power-snapshot; dmesg | grep -E "typec (startup|irq|comparison|ack_check)|charger_vbus";
else echo "Combined capture guard did not match"; fi;
'@
        $command = ($command -replace '\r?\n\s*', ' ') + ' '
    }
    if ($ChargerStatus -eq 'ReadCombinedIdle') {
        $command = @'
a=/sys/bus/platform/devices/cpu-idle-test/arm_cpu;
if test "$(uname -r)" = 6.18.66-t510-charger-typec-cpu-idle && test "$(cat "$a")" = -1;
then for f in /sys/devices/system/cpu/cpu[0-9]*/cpuidle/state1/disable; do printf "%s was " "$f"; cat "$f"; echo 1 >"$f"; done;
cat /proc/sys/kernel/random/boot_id; /bin/power-snapshot; dmesg | grep -Ei "smt510-cpuidle|PSCI|RCU|warning|BUG:"; else echo "Idle window is still armed or wrong kernel"; fi;
'@
        $command = ($command -replace '\r?\n\s*', ' ') + ' '
    }
    if ($WakeSnapshot) {
        $command = @'
case "$(uname -r)" in *-wake-cpu-idle|*-broadcast-cpu-idle)
a=/sys/bus/platform/devices/cpu-idle-test;
printf 'arm_cpu='; cat "$a/arm_cpu"; cat "$a/idle_counts";
grep -E '^processor[[:space:]]*:|^CPU part[[:space:]]*:' /proc/cpuinfo;
for f in /sys/devices/system/cpu/cpu[0-9]*/cpuidle/state1/disable; do printf "%s " "$f"; cat "$f"; done;
if test -x /bin/power-snapshot; then /bin/power-snapshot; else
for c in /sys/devices/system/cpu/cpu[0-9]*; do printf "%s affinity " "$c"; od -An -v -t x1 "$c/of_node/reg"; done; fi;;
*) echo "Unexpected wake-test image";; esac;
'@
        $command = ($command -replace '\r?\n\s*', ' ') + ' '
    }
    if ($AndroidRootCheck) {
        $command = @'
uname -r; echo "=== Android read-only root probe ===";
/bin/android-root-check; printf "android-root-check status=%s\n" "$?";
echo "=== mounts after the probe ===";
grep -E '(/dev/mmcblk0p(25|26|33)| /android-root| /data )' /proc/mounts || :;
dmesg | grep -E 'EXT4-fs|mmcblk0.*p25|partition table' | tail -15;
'@
        $command = ($command -replace '\r?\n\s*', ' ') + ' '
    }
    if ($AndroidInitCheck -or $PolicyConsole -or $RealInitDomain -or $AndroidServices) {
        $command = @'
uname -r; echo "=== bounded Android init ===";
if /bin/android-root-check; then /bin/android-init-guard; printf "android-init-guard status=%s\n" "$?"; else echo "Skipping init launch after root check failure"; fi;
echo "=== Android init messages ===";
dmesg | grep -Ei 'ANDROID_INIT_PROBE|ANDROID_POLICY_PROBE|ANDROID_REAL_SETUP|ANDROID_SERVICES_PROBE|MAC_POLICY_LOAD|type=1403|first stage|init:|selinux|denied' | tail -60;
echo "=== persistent mounts ==="; grep -E '(/dev/mmcblk0p(25|26|33)| /android-first-stage| /data )' /proc/mounts || :;
'@
        $command = ($command -replace '\r?\n\s*', ' ') + ' '
    }
    if ($CameraInput) {
        $command = 'echo "=== Kernel input, panel and camera inventory ==="; cat /proc/bus/input/devices; ls -l /sys/class/input /sys/class/drm /sys/class/graphics /sys/class/backlight /sys/class/camera /sys/class/video4linux /sys/class/media /dev/fb* /dev/video* /dev/media* /dev/v4l-subdev*; for item in name virtual_size stride bits_per_pixel; do path="/sys/class/graphics/fb0/$item"; if test -r "$path"; then printf "fb0 %s=" "$item"; cat "$path"; fi; done' + "`r" + $command
    }
    if ($AndroidHealth) {
        $command = 'printf "SMT510_PSI: "; cat /proc/pressure/memory; ' + $command
    }
    if ($DrmPattern) {
        $command = 'echo "SMT510_DRM_PATTERN: starting"; /bin/drm-pattern; printf "SMT510_DRM_PATTERN: status=%s\n" "$?"' + "`r" + $command
    }
    if ($TrustonicProbe) {
        $androidCommand = $command + 'printf "%s%s\n" PROBE_ COMPLETE'
        $bind = @'
parameter=/sys/module/mcDrvModule/parameters/probe_enabled;
driver=/sys/bus/platform/drivers/mcd;
if test "$(tr -d '\000' </proc/device-tree/tee/compatible)" = samsung,exynos-tee && test -w "$parameter" && test -w "$driver/bind" && test "$(blockdev --getro /dev/mmcblk0p33)" = 1; then
printf 'SMT510_TRUSTONIC_PROBE: enabling the board probe\n';
printf 'Y\n' >"$parameter" && printf 'tee\n' >"$driver/bind" && test -c /dev/mobicore;
else false; fi
'@
        $bind = $bind -replace '\r?\n\s*', ' '
        $command = 'if ( ' + $bind + ' ); then printf "%s%s\n" SMT510_TRUSTONIC_ READY; ' +
            'else echo "SMT510_TRUSTONIC_PROBE: real device probe failed"; dmesg | grep -Ei "mobicore|trustonic|tee:|fastcall" | tail -50; printf "%s%s\n" PROBE_ COMPLETE; fi'
    }
    if ($KbaseProbe) {
        $command = @'
echo "=== Mali device inventory ===";
ls -l /dev/mali* /sys/bus/platform/devices/11500000.gpu/driver /sys/bus/platform/devices/11400000.clock-controller/driver;
d=/tmp/kbase-debug; mkdir -p "$d";
if mount -t debugfs -o ro debugfs "$d"; then
echo "=== Deferred probes ==="; cat "$d/devices_deferred";
echo "=== G3D clocks ==="; grep -i g3d "$d/clk/clk_summary";
umount "$d"; fi; rmdir "$d";
echo "=== G3D kernel messages ==="; dmesg | grep -Ei '11500000|11400000|11c840a0|mali|g3d' | tail -45;
'@
        $command = ($command -replace '\r?\n\s*', ' ') + ' '
    }
    if ($AndroidPolicyInventory) {
        $command = @'
r=/android-policy; mkdir -p "$r";
if test "$(blockdev --getro /dev/mmcblk0p25)" = 1 && test "$(blockdev --getro /dev/mmcblk0p26)" = 1 && mount -t ext4 -o ro,noload /dev/mmcblk0p25 "$r"; then
if mount -t ext4 -o ro,noload /dev/mmcblk0p26 "$r/vendor"; then
for f in "$r"/vendor/etc/selinux/precompiled_sepolicy* "$r"/system*/etc/selinux/*.sha256 "$r"/product/etc/selinux/*.sha256; do test ! -f "$f" || sha256sum "$f"; done;
ls -l /proc/device-tree/firmware/android/vbmeta/parts /sys/class/misc/device-mapper /dev/mapper/control 2>&1;
cat /sys/class/block/mmcblk0p14/uevent /sys/class/block/mmcblk0p22/uevent;
umount "$r/vendor"; fi; umount "$r"; fi;
'@
        $command = ($command -replace '\r?\n\s*', ' ') + ' '
    }
    if ($AndroidPolicyPreviousBoot) {
        $command = @'
mkdir -p /probe-pstore;
if mount -t pstore -o ro pstore /probe-pstore; then
ls -l /probe-pstore;
for f in /probe-pstore/*; do test -r "$f" || continue; echo "$f";
grep -aEi 'ANDROID_POLICY_PROBE|policy load|MAC_POLICY_LOAD|type=1403|avc:|SELinux:|init first stage' "$f" | tail -70; done;
umount /probe-pstore; fi;
'@
        $command = ($command -replace '\r?\n\s*', ' ') + ' '
    }
    if ($IdleCpu -ge 0) {
        $idleArgs = "$IdleCpu"
        if ($IdleSource -ge 0) { $idleArgs += " $IdleSource $IdleGapMs" }
        $command = 'r=$(uname -r); if test "$r" = 6.18.66-t510-charger-wake-cpu-idle || test "$r" = 6.18.66-t510-charger-broadcast-cpu-idle || grep -qx "charger trace complete" /combined-cable.log; then /bin/cpu-idle-test ' +
            $idleArgs +
            '; printf "cpu-idle-test status=%s\n" "$?"; dmesg | grep -E "smt510-cpuidle|PSCI|RCU stall"; else echo "Wait for cable capture to finish"; fi; '
    }
    if ($ChargerStatus -eq 'Rearm') {
        $command = 'drv=/sys/bus/i2c/drivers/s2mu005-t510-inhibit; if test "$(uname -r)" = 6.18.66-t510-charger-inhibit && test -L "$drv/1-003d"; then echo 1-003d > "$drv/unbind" && echo 1-003d > "$drv/bind" && /bin/charger-snapshot; else echo "Unexpected charger diagnostic binding"; fi; '
    }
    if (!$KbaseProbe -and !$AndroidServices -and !$RealInitDomain -and !$PolicyConsole -and !$AndroidPolicyPreviousBoot -and !$AndroidPolicyInventory -and !$AndroidInitCheck -and !$AndroidRootCheck -and !$WakeSnapshot -and $IdleCpu -lt 0 -and $ChargerStatus -notin @('RearmEdge', 'StartEdgeTrace', 'ReadEdgeTrace',
        'StartCombinedCable', 'ReadCombinedCable', 'ReadCombinedIdle')) { $command += 'dmesg; ' }
    if (!$TrustonicProbe) { $command += 'printf "%s%s\n" PROBE_ COMPLETE' }
    if ($TrustonicProbe -or $DrmPattern) { $serial.Write("`u{3}") }
    $nextHandshake = [DateTime]::UtcNow
    $sentCommand = $false
    $sentAndroid = $false
    $tail = ''
    do {
        if (-not $sentCommand -and [DateTime]::UtcNow -ge $nextHandshake) {
            $serial.Write("`r" + 'printf "%s%s\n" PROBE_ READY' + "`r")
            $nextHandshake = [DateTime]::UtcNow.AddSeconds(3)
        }
        $data = $serial.ReadExisting()
        if ($data) {
            Add-Content -LiteralPath $serialLog -Value $data -NoNewline
            $tail = $tail + $data
            if ($RealInitDomain -and $sentCommand -and $tail -match 'ANDROID_REAL_SETUP: second_stage context=u:r:init:s0; stopped before services') { return }
            if ($RealInitDomain -and $sentCommand -and $tail -match 'restorecon failed of /system/bin/init failed:|execv\("/system/bin/init"\) failed') {
                throw 'Android reported a fatal error before the init-domain marker'
            }
            if ($PolicyConsole -and $sentCommand -and $tail -match 'SMT510_POLICY_COMMIT: installed policy accepted') { return }
            if ($AndroidHealth -and $sentCommand -and $tail -match 'SMT510_HEALTH: result=(PASS|FAIL)[^\r\n]*[\r\n]') { return }
            if ($tail -match 'PROBE_COMPLETE') {
                if ($RecoveryAfterProbe) { $serial.Write("/bin/reboot-recovery`r") }
                return
            }
            if (-not $sentCommand -and $tail -match 'PROBE_READY') {
                $serial.Write("$command`r")
                $sentCommand = $true
            }
            if ($TrustonicProbe -and $sentCommand -and !$sentAndroid -and $tail -match 'SMT510_TRUSTONIC_READY') {
                $serial.Write("$androidCommand`r")
                $sentAndroid = $true
            }
            if ($tail.Length -gt 128) { $tail = $tail.Substring($tail.Length - 128) }
        }
        Start-Sleep -Milliseconds 200
    } until ([DateTime]::UtcNow -ge $deadline)
    throw "Serial probe did not complete within $TimeoutSeconds seconds"
} finally {
    try { $serial.Dispose() }
    catch [System.IO.IOException] {
        '{0:o} Error closing serial port after disconnect: {1}' -f [DateTime]::UtcNow, $_.Exception.Message |
            Add-Content -LiteralPath $portLog
    }
}
