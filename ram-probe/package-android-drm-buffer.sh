#!/usr/bin/env bash
set -euo pipefail

probe=$(realpath "$(dirname "$0")")
checkout=$(realpath "${1:?Pass the Lineage build directory}")
evidence=$(realpath "${2:?Pass the evidence directory}")
root=$checkout/kernel-build
before=$root/runs/kbase-guarded-drm-pattern
after=$root/runs/kbase-guarded-android-drm-buffer
kernel_baseline=$before
live_ui=${SMT510_LIVE_UI:-0}
if [[ "$live_ui" = 1 ]]; then
    after=$root/runs/kbase-guarded-live-ui
fi
if [[ ${SMT510_COMPARE_UI:-0} = 1 ]]; then
    [[ "$live_ui" = 1 ]]
    after=$root/runs/kbase-guarded-live-ui-compare
fi
if [[ ${SMT510_UI_STATE:-0} = 1 ]]; then
    [[ "$live_ui" = 1 && "${SMT510_COMPARE_UI:-0}" = 1 ]]
    after=$root/runs/kbase-guarded-ui-state-directboot
    kernel_baseline=$root/runs/kbase-guarded-ui-state-kernel
fi
if [[ ${SMT510_UI_WATCH:-0} = 1 ]]; then
    [[ "${SMT510_UI_STATE:-0}" = 1 ]]
    after=$root/runs/kbase-guarded-ui-watch
    kernel_baseline=$root/runs/kbase-guarded-ui-watch-kernel
fi
watch_user=shell
launcher_argument=
if [[ ${SMT510_UI_WATCH_OWNER:-0} = 1 ]]; then
    [[ "${SMT510_UI_WATCH:-0}" = 1 ]]
    after=$root/runs/kbase-guarded-ui-watch-owner
    watch_user=system
    launcher_argument=' wait-unlocked'
fi
if [[ ${SMT510_UI_WATCH_LOCK:-0} = 1 ]]; then
    [[ "${SMT510_UI_WATCH_OWNER:-0}" = 1 ]]
    after=$root/runs/kbase-guarded-ui-watch-lock
fi
if [[ ${SMT510_PSI_HEALTH:-0} = 1 ]]; then
    [[ "${SMT510_UI_WATCH_LOCK:-0}" = 1 ]]
    after=$root/runs/kbase-guarded-psi-health
    kernel_baseline=$root/runs/kbase-guarded-psi-health-kernel
fi
vendor=$checkout/artifacts/vendor.img
guard_flags=()
if [[ ${SMT510_DRM_COMPOSER:-0} = 1 ]]; then
    [[ "${SMT510_PSI_HEALTH:-0}" = 1 ]]
    after=$root/runs/kbase-guarded-drm-composer
    if [[ ${SMT510_DESKTOP:-0} = 1 ]]; then
        kernel_baseline=$root/runs/kbase-guarded-desktop-kernel
        after=$root/runs/kbase-guarded-desktop
        if [[ ${SMT510_COPY_COMPARE:-0} = 1 ]]; then
            after=$root/runs/kbase-guarded-copy-compare
            if [[ ${SMT510_CACHE_TEST:-0} = 1 ]]; then
                after=$root/runs/kbase-guarded-display-cache
                if [[ ${SMT510_CACHE_USAGE:-0} = 1 ]]; then
                    after=$root/runs/kbase-guarded-display-cache-usage
                    if [[ ${SMT510_ATOMIC:-0} = 1 ]]; then
                        after=$root/runs/kbase-guarded-display-fence
                        # Keep the tested atomic composer intact.
                        if [[ ${SMT510_PRIVATE_FENCE:-0} = 1 ]]; then
                            after=$root/runs/kbase-guarded-display-private-fence
                        fi
                        # Needs the simpledrm XBGR8888 kernel patch.
                        if [[ ${SMT510_ZERO_COPY:-0} = 1 ]]; then
                            after=$after-zero-copy
                        fi
                    fi
                fi
                kernel_baseline=$root/runs/kbase-guarded-display-cache-kernel
            fi
        fi
        guard_flags+=(-DANDROID_DESKTOP)
    fi
    guard_flags+=(-DANDROID_DRM_COMPOSER)
    bash "$probe/build-drm-composer.sh" "$checkout/platform" "$after/hwcomposer.exynos7904.so"
fi
system=$checkout/artifacts/vndk30-system-verified.raw.img
manifest=$checkout/artifacts/cgroup-retest/matched-files.sha256
secilc=$checkout/platform/out-smt510-mainline/host/linux-x86/bin/secilc
stage=$(mktemp -d "$root/build/drm-buffer.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
mkdir -p "$stage/rootfs" "$after" "$evidence"

printf '%s  %s\n' \
    edb2b5519c7b81084328d6bcbbac00d6960750e74280b2255dfc302abcabe7cd "$before/initramfs.lzma" \
    2b0832168038a14028ecfb7486f1ecb4a5a1094bed911385ea9f8c525c8079b7 "$vendor" | sha256sum -c -
(cd "$stage/rootfs" && xz --format=lzma -dc "$before/initramfs.lzma" |
    cpio -idmu --no-absolute-filenames --quiet)
cmp "$manifest" "$stage/rootfs/etc/smt510-system.sha256"
image=$stage/rootfs/etc/smt510-keymint.ext4
gralloc=$stage/rootfs/etc/smt510-gralloc.ext4
debugfs -R "dump /plat_sepolicy.cil $stage/policy.cil" "$image"
debugfs -R "dump /vendor_file_contexts $stage/drm_file_contexts" "$gralloc"
debugfs -R "dump /etc/init/android.hardware.graphics.composer@2.1-service.rc $stage/composer.rc" "$vendor"
test -s "$stage/policy.cil" && test -s "$stage/drm_file_contexts" && test -s "$stage/composer.rc"
if grep -q '/dev/dri' "$stage/drm_file_contexts"; then exit 1; fi
printf '\n/dev/dri(/.*)? u:object_r:graphics_device:s0\n' >> "$stage/drm_file_contexts"
exec_label=hal_graphics_composer_default_exec
if [[ "$live_ui" = 1 ]]; then
    exec_label=smt510_live_drm_exec
    cat >> "$stage/policy.cil" <<'CIL'

(type smt510_live_drm)
(typeattributeset domain (smt510_live_drm))
(typeattributeset coredomain (smt510_live_drm))
(type smt510_live_drm_exec)
(typeattributeset file_type (smt510_live_drm_exec))
(typeattributeset exec_type (smt510_live_drm_exec))
(typeattributeset system_file_type (smt510_live_drm_exec))
(typetransition init smt510_live_drm_exec process smt510_live_drm)
(allow init smt510_live_drm_exec (file (getattr open read execute map)))
(allow init smt510_live_drm (process (transition siginh rlimitinh)))
(allow init smt510_live_drm (process2 (nosuid_transition)))
(allow smt510_live_drm smt510_live_drm_exec (file (getattr open read execute map entrypoint)))
(allow smt510_live_drm graphics_device (dir (search)))
(allow smt510_live_drm graphics_device (chr_file (open read write getattr ioctl map)))
(allow init shell (process2 (nosuid_transition)))
(allow shell smt510_live_drm (unix_stream_socket (connectto)))
CIL
    cat >> "$stage/composer.rc" <<'RC'

service vendor.live-ui-drm /vendor/lost+found/drm-buffer
    user system
    group graphics drmrpc
    disabled
    oneshot
    timeout_period 85
    stdio_to_kmsg

service vendor.live-ui-capture /vendor/lost+found/capture-ui capture
    user shell
    group shell
    seclabel u:r:shell:s0
    disabled
    oneshot
    timeout_period 85
    stdio_to_kmsg

on property:sys.boot_completed=1
RC
    if [[ ${SMT510_PSI_HEALTH:-0} = 1 ]]; then
        printf '    start vendor.ui-health\n' >> "$stage/composer.rc"
    fi
    if [[ ${SMT510_UI_WATCH:-0} = 1 ]]; then
        cat >> "$stage/composer.rc" <<'RC'
    start vendor.ui-watch

on property:sys.boot_completed=1 && property:sys.user.0.ce_available=true
    start vendor.ui-state

on property:init.svc.vendor.ui-state=stopped && property:sys.boot_completed=1 && property:sys.user.0.ce_available=true
    start vendor.live-ui-drm
    start vendor.live-ui-capture

service vendor.ui-watch /system/bin/sh /vendor/lost+found/ui-state.sh watch
RC
        printf '    user %s\n' "$watch_user" >> "$stage/composer.rc"
        cat >> "$stage/composer.rc" <<'RC'
    group shell
    seclabel u:r:shell:s0
    disabled
    oneshot
    timeout_period 80
RC
    else
        if [[ ${SMT510_UI_STATE:-0} = 1 ]]; then
            printf '    exec_start vendor.ui-state\n' >> "$stage/composer.rc"
        fi
        printf '    start vendor.live-ui-drm\n    start vendor.live-ui-capture\n' >> "$stage/composer.rc"
    fi
    if [[ ${SMT510_UI_STATE:-0} = 1 ]]; then
        printf '\nservice vendor.ui-state /system/bin/sh /vendor/lost+found/ui-state.sh%s\n' \
            "$launcher_argument" >> "$stage/composer.rc"
        cat >> "$stage/composer.rc" <<'RC'
    user shell
    group shell
    seclabel u:r:shell:s0
    disabled
    oneshot
    timeout_period 150
RC
    fi
    if [[ ${SMT510_PSI_HEALTH:-0} = 1 ]]; then
        cat >> "$stage/composer.rc" <<'RC'

service vendor.ui-health /system/bin/sh /vendor/lost+found/ui-state.sh health
    user shell
    group shell
    seclabel u:r:shell:s0
    disabled
    oneshot
    timeout_period 780
RC
    fi
else
    printf '\n(allow init hal_graphics_composer_default (process2 (nosuid_transition)))\n' >> "$stage/policy.cil"
    cat >> "$stage/composer.rc" <<'RC'

service vendor.android-drm-buffer /vendor/lost+found/drm-buffer
    user system
    group graphics drmrpc
    disabled
    oneshot
    timeout_period 45
    stdio_to_kmsg

on property:sys.boot_completed=1
    start vendor.android-drm-buffer
RC
fi
if [[ ${SMT510_DRM_COMPOSER:-0} = 1 ]]; then
    sed -i '/^on property:init.svc.vendor.ui-state=stopped/,/^$/d' "$stage/composer.rc"
    ! grep -q 'start vendor.live-ui-' "$stage/composer.rc"
    sed -i '/^service vendor.hwcomposer-2-1 /a\    stdio_to_kmsg' "$stage/composer.rc"
    if [[ ${SMT510_DESKTOP:-0} = 1 ]]; then
        sed -i '/^    start vendor.ui-state$/d' "$stage/composer.rc"
        printf '\n(genfscon sysfs /devices/platform/soc@0/13830000.i2c/i2c-0/0-003b/power_supply/battery (u object_r sysfs_battery ((s0) (s0))))\n' >> "$stage/policy.cil"
    fi
    cat >> "$stage/composer.rc" <<'RC'

on property:init.svc.vendor.hwcomposer-2-1=running
    start vendor.composer-log

service vendor.composer-log /system/bin/sh /vendor/lost+found/ui-state.sh composer
    user shell
    group shell log
    seclabel u:r:shell:s0
    disabled
    oneshot
    timeout_period 160
RC
    cp "$stage/composer.rc" "$evidence/composer.rc"
fi
install -m 0755 "$after/drm-buffer" "$stage/drm-buffer"
bash "$probe/../scripts/verify-mainline-policy.sh" "$system" "$vendor" "$secilc" \
    "$stage/policy-check" "$stage/policy.cil" > "$evidence/policy-check.log"

add_file() {
    local source=$1 target=$2 label=$3 mode=$4
    debugfs -w -R "write $source $target" "$image"
    debugfs -w -R "set_inode_field $target uid 0" "$image"
    debugfs -w -R "set_inode_field $target gid 0" "$image"
    debugfs -w -R "set_inode_field $target mode $mode" "$image"
    printf 'u:object_r:%s:s0\0' "$label" > "$stage/label"
    debugfs -w -R "ea_set -f $stage/label $target security.selinux" "$image"
    debugfs -R "ea_get -f $stage/label-readback $target security.selinux" "$image"
    cmp "$stage/label" "$stage/label-readback"
    debugfs -R "cat $target" "$image" | cmp "$source" -
}
if [[ ${SMT510_CACHE_TEST:-0} = 1 ]]; then
    [[ "$after" = "$root/runs/kbase-guarded-display-cache" || "$after" = "$root/runs/kbase-guarded-display-cache-usage" || "$after" = "$root/runs/kbase-guarded-display-fence" || "$after" = "$root/runs/kbase-guarded-display-private-fence" || "$after" = "$root/runs/kbase-guarded-display-fence-zero-copy" || "$after" = "$root/runs/kbase-guarded-display-private-fence-zero-copy" ]]
    debugfs -R 'cat /lib64/libui.so' "$gralloc" | cmp "$checkout/artifacts/legacy-gralloc/lib64/libui.so" -
    debugfs -w -R 'rm /lib64/libui.so' "$gralloc"
    image=$gralloc add_file "$checkout/artifacts/display-cache/lib64/libui.so" /lib64/libui.so system_lib_file 0100644
fi
debugfs -w -R 'rm /plat_sepolicy.cil' "$image"
add_file "$stage/policy.cil" /plat_sepolicy.cil sepolicy_file 0100644
add_file "$stage/composer.rc" /composer.rc vendor_configs_file 0100644
if [[ ${SMT510_DRM_COMPOSER:-0} = 1 ]]; then
    add_file "$after/hwcomposer.exynos7904.so" /hwcomposer.exynos7904.so vendor_file 0100644
fi
add_file "$stage/drm_file_contexts" /drm_file_contexts vendor_configs_file 0100644
add_file "$stage/drm-buffer" /lib64/drm-buffer "$exec_label" 0100755
if [[ "$live_ui" = 1 ]]; then
    add_file "$stage/drm-buffer" /lib64/capture-ui shell_exec 0100755
fi
if [[ ${SMT510_UI_STATE:-0} = 1 ]]; then
    add_file "$probe/ui-probe/run.sh" /lib64/ui-state.sh shell_exec 0100644
    add_file "$after/ui-probe.apk" /lib64/ui-probe.apk shell_data_file 0100644
fi
e2fsck -fn "$image"

aarch64-linux-gnu-gcc -Wall -Wextra -Werror -O2 -static -s \
    -DANDROID_SECOND_STAGE -DANDROID_APEX_LOOP -DANDROID_TEE_TRACE -DANDROID_FULL_APEX \
    -DANDROID_MATCHED_ROM -DANDROID_LEGACY_GRALLOC -DANDROID_ION_LABEL -DANDROID_FMQ_MEMFD \
    -DANDROID_RAM_METADATA -DANDROID_RAM_PERSISTENT -DANDROID_SOFTWARE_KEYMINT \
    -DANDROID_OPTIONAL_GPU_ACCOUNTING -DANDROID_DRM_ANDROID_BUFFER \
    "${guard_flags[@]}" "$probe/android-init-guard.c" -o "$stage/rootfs/bin/android-init-guard"
(
    cd "$stage/rootfs"
    LC_ALL=C find . -print0 | LC_ALL=C sort -z |
        cpio --null --create --format=newc --owner=0:0 --reproducible --quiet
) | xz --format=lzma -6 > "$stage/guarded.lzma"
export SMT510_PREBUILT_INITRAMFS=$stage/guarded.lzma
export SMT510_PREBUILT_INITRAMFS_SHA256=$(sha256sum "$SMT510_PREBUILT_INITRAMFS" | cut -d' ' -f1)
export SMT510_SERIAL_ONLY_CONSOLE=1
cp "$kernel_baseline"/{Image,exynos7904-t510.dtb,busybox-arm64,kernel-release.txt,kernel.config} "$after/"
bash "$probe/package-probe.sh" "$root" "$after" 6.18 android-services-netfilter "$manifest"
cmp "$kernel_baseline/Image" "$after/Image"
cp "$before/embedded.dtb" "$stage/expected.dtb"
if [[ ${SMT510_DESKTOP:-0} = 1 ]]; then
    dt="$stage/expected.dtb"
    fdtput -t s "$dt" /soc@0/pinctrl@11cb0000/key-power-pins samsung,pins gpa1-7 gpa1-5 gpa1-6
    for key in Up Down; do
        node=/gpio-keys/volume-${key,,}
        pin=5 code=115
        if [[ $key = Down ]]; then pin=6 code=114; fi
        fdtput -c "$dt" "$node"
        fdtput -t s "$dt" "$node" label "Volume $key"
        fdtput -t i "$dt" "$node" linux,code "$code"
        fdtput -t i "$dt" "$node" gpios 44 "$pin" 1
    done
fi
fdtput -t x "$stage/expected.dtb" /chosen linux,initrd-end \
    "$(fdtget -t x "$after/embedded.dtb" /chosen linux,initrd-end)"
diff -u <(dtc -q -I dtb -O dts -s "$stage/expected.dtb") \
    <(dtc -q -I dtb -O dts -s "$after/embedded.dtb")
cp "$after/boot-6.18-ram-probe.img" "$evidence/"
(cd "$evidence" && sha256sum boot-6.18-ram-probe.img > boot.sha256)
