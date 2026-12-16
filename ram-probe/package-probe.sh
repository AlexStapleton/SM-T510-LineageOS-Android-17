#!/usr/bin/env bash
set -euo pipefail

project=$1
run=$2
version=${3:-6.15}
diagnostic=${4:-}
system_manifest=${5:-}
if [[ -n "$system_manifest" ]]; then
    test "$diagnostic" = android-services-netfilter
    system_manifest=$(realpath -e -- "$system_manifest")
    test -s "$system_manifest"
fi
full_apex=false
trustonic=false
if [[ "$diagnostic" = android-services-apex || "$diagnostic" = android-services-netfilter ]]; then
    full_apex=true
fi
if [ "$diagnostic" = android-services-trustonic ] || $full_apex; then
    trustonic=true
fi
build=$project/build
image=$run/boot-$version-ram-probe.img
stage=$(mktemp -d "$build/package.XXXXXX")
rootfs=$stage/initramfs
mkdir -p "$rootfs"/{bin,dev,proc,sys}
install -m 0755 "$project/ram-probe/init" "$rootfs/init"
install -m 0755 "$run/busybox-arm64" "$rootfs/bin/busybox"
if [ "$diagnostic" = thermistor ] || [[ "$diagnostic" = charger-* ]]; then
    install -m 0755 "$project/ram-probe/thermistor-sample" "$rootfs/bin/thermistor-sample"
    install -m 0644 "$project/ram-probe/thermistor-convert.awk" "$rootfs/bin/thermistor-convert.awk"
    aarch64-linux-gnu-gcc -Wall -Wextra -Werror -O2 -static -s \
        "$project/ram-probe/watch-power.c" -o "$rootfs/bin/watch-power"
fi
if [[ "$diagnostic" = charger-* ]]; then
    install -m 0755 "$project/ram-probe/charger-snapshot" "$rootfs/bin/charger-snapshot"
    sh -n "$rootfs/bin/charger-snapshot"
fi
if [[ "$diagnostic" = charger-all-off || "$diagnostic" = charger-vbus-irq || "$diagnostic" = charger-usb-observe || "$diagnostic" = charger-typec-* ]]; then
    install -m 0755 "$project/ram-probe/charger-trace" "$rootfs/bin/charger-trace"
    sh -n "$rootfs/bin/charger-trace"
fi
if [[ "$diagnostic" = charger-usb-observe || "$diagnostic" = charger-typec-* || "$diagnostic" = *-cpu-idle ]]; then
    install -m 0755 "$project/ram-probe/power-snapshot" "$rootfs/bin/power-snapshot"
    sh -n "$rootfs/bin/power-snapshot"
fi
if [[ "$diagnostic" = *-cpu-idle ]]; then
    install -m 0755 "$project/ram-probe/cpu-idle-test" "$rootfs/bin/cpu-idle-test"
    aarch64-linux-gnu-gcc -Wall -Wextra -Werror -O2 -static -s \
        "$project/ram-probe/cpu-wake-latency.c" -o "$rootfs/bin/cpu-wake-latency"
    sh -n "$rootfs/bin/cpu-idle-test"
fi
if [[ "$diagnostic" = android-* ]]; then
    install -m 0755 "$project/ram-probe/android-root-check" "$rootfs/bin/android-root-check"
    sh -n "$rootfs/bin/android-root-check"
fi
if [[ -n "$system_manifest" ]]; then
    install -D -m 0644 "$system_manifest" "$rootfs/etc/smt510-system.sha256"
    # tmpfs gets a transition label when Android loads policy. Keep this inode
    # on a read-only ext4 filesystem in the initramfs so it retains its xattr.
    cgroup_path=system/etc/task_profiles/cgroups_28.json
    system_files=$(dirname -- "$system_manifest")
    cgroup_hash=$(awk -v path="$cgroup_path" '$2 == path {print $1}' "$system_manifest")
    [[ "$cgroup_hash" =~ ^[0-9a-f]{64}$ ]]
    printf '%s  %s\n' "$cgroup_hash" "$system_files/$cgroup_path" | sha256sum -c -
    mkdir "$stage/cgroup-files"
    python3 - "$system_files/$cgroup_path" "$stage/cgroup-files/cgroups_28.json" <<'PY'
import json
from pathlib import Path
import sys

source, destination = map(Path, sys.argv[1:])
descriptor = json.loads(source.read_bytes())
controllers = descriptor["Cgroups"]
if len(controllers) != 1 or controllers[0]["Controller"] != "schedtune":
    raise SystemExit("Unexpected API 28 cgroup descriptor")
controllers[0]["Optional"] = True
destination.write_text(json.dumps(descriptor, indent=2) + "\n", encoding="utf-8")
PY
    chmod 0644 "$stage/cgroup-files/cgroups_28.json"
    printf 'u:object_r:cgroup_desc_file:s0\0' > "$stage/cgroup-label"
    cgroup_image=$rootfs/etc/smt510-cgroups.ext4
    truncate -s 1M "$cgroup_image"
    mke2fs -q -F -t ext4 -b 1024 -O ^has_journal -d "$stage/cgroup-files" "$cgroup_image"
    debugfs -w -R 'set_inode_field /cgroups_28.json uid 0' "$cgroup_image"
    debugfs -w -R 'set_inode_field /cgroups_28.json gid 0' "$cgroup_image"
    debugfs -w -R "ea_set -f $stage/cgroup-label /cgroups_28.json security.selinux" "$cgroup_image"
    debugfs -R "ea_get -f $stage/cgroup-label-readback /cgroups_28.json security.selinux" "$cgroup_image"
    cmp "$stage/cgroup-label" "$stage/cgroup-label-readback"
    debugfs -R 'cat /cgroups_28.json' "$cgroup_image" | cmp "$stage/cgroup-files/cgroups_28.json" -
fi
if [[ "$diagnostic" = android-* && "$diagnostic" != android-root ]]; then
    guard=$project/ram-probe/android-init-guard.c
    stop=$project/ram-probe/android-init-stop.c
    guard_flags=()
    if [[ "$diagnostic" = android-policy* ]]; then stop=$project/ram-probe/android-policy-check.c; fi
    if [ "$diagnostic" = android-real-setup ]; then
        stop=$project/ram-probe/android-real-setup.c
        guard_flags=(-DANDROID_REAL_SETUP)
    fi
    if [[ "$diagnostic" = android-services* ]]; then
        guard_flags=(-DANDROID_SECOND_STAGE)
    fi
    if [[ "$diagnostic" = android-services-loop || "$diagnostic" = android-services-tee ]] || $trustonic; then
        guard_flags+=(-DANDROID_APEX_LOOP)
    fi
    if [ "$diagnostic" = android-services-tee ] || $trustonic; then
        guard_flags+=(-DANDROID_TEE_TRACE)
    fi
    if $full_apex; then
        guard_flags+=(-DANDROID_FULL_APEX)
    fi
    if [[ -n "$system_manifest" ]]; then
        guard_flags+=(-DANDROID_MATCHED_ROM)
    fi
    aarch64-linux-gnu-gcc -Wall -Wextra -Werror -O2 -static -s "${guard_flags[@]}" "$guard" -o "$rootfs/bin/android-init-guard"
    if [[ "$diagnostic" != android-services* ]]; then
        aarch64-linux-gnu-gcc -Wall -Wextra -Werror -O2 -static -s "$stop" -o "$rootfs/bin/android-init-stop"
    fi
fi
if [ "$diagnostic" = charger-status ]; then
    aarch64-linux-gnu-gcc -Wall -Wextra -Werror -O2 -static -s \
        "$project/ram-probe/charger-status.c" -o "$rootfs/bin/charger-status"
fi
aarch64-linux-gnu-as "$project/ram-probe/reboot-recovery.S" -o "$stage/reboot-recovery.o"
aarch64-linux-gnu-ld -s "$stage/reboot-recovery.o" -o "$rootfs/bin/reboot-recovery"
bash -n "$rootfs/init"
if [[ -n "${SMT510_PREBUILT_INITRAMFS:-}" ]]; then
    test -n "${SMT510_PREBUILT_INITRAMFS_SHA256:-}"
    printf '%s  %s\n' "$SMT510_PREBUILT_INITRAMFS_SHA256" "$SMT510_PREBUILT_INITRAMFS" | sha256sum -c -
    cp "$SMT510_PREBUILT_INITRAMFS" "$run/initramfs.lzma"
else
    (
        cd "$rootfs"
        LC_ALL=C find . -print0 | LC_ALL=C sort -z | cpio --null --create --format=newc --owner=0:0 --reproducible
    ) | xz --format=lzma -6 > "$run/initramfs.lzma"
fi
xz --format=lzma -t "$run/initramfs.lzma"

unzip -q "$project/inputs/uniLoader.zip" -d "$stage"
loaders=("$stage"/uniLoader-*)
test "${#loaders[@]}" -eq 1 && test -d "${loaders[0]}"
loader=${loaders[0]}
cd "$loader"
cp "$run/Image" blob/Image
cp "$run/exynos7904-t510.dtb" blob/dtb
touch blob/ramdisk
# The Samsung bootloader loads the external ramdisk itself.
initrd_size=$(stat -c %s "$run/initramfs.lzma")
printf -v initrd_end '%x' "$((0x89000000 + initrd_size))"
fdtput -t x blob/dtb /chosen linux,initrd-end "$initrd_end"
if $trustonic; then
    interrupt_parent=$(fdtget -t x blob/dtb / interrupt-parent)
    fdtput -c blob/dtb /tee
    fdtput -t s blob/dtb /tee compatible samsung,exynos-tee
    fdtput -t x blob/dtb /tee interrupt-parent "$interrupt_parent"
    fdtput -t x blob/dtb /tee interrupts 0 df 0
fi
if [ "$version" = 6.15 ]; then
    boot_cmdline='exynos7885.dispaud=1'
    fdtput -t s blob/dtb /chosen bootargs 'pmos.nosplash exynos7885.dispaud=1 cma=128M rdinit=/init console=tty0'
    fdtput -t s blob/dtb /soc@0/gpu@11500000 status disabled
else
    boot_cmdline='rdinit=/init'
    if [[ "${SMT510_SERIAL_ONLY_CONSOLE:-0}" = 1 ]]; then
        [[ "$diagnostic" = android-services* ]]
    else
        boot_cmdline+=" console=tty0"
    fi
    if [[ "$diagnostic" = android-* && "$diagnostic" != android-root ]]; then
        boot_cmdline="$boot_cmdline androidboot.hardware=exynos7904 androidboot.selinux=enforcing"
    fi
    if [[ "$diagnostic" = android-policy* || "$diagnostic" = android-real-setup || "$diagnostic" = android-services* ]]; then
        boot_cmdline="$boot_cmdline audit=1"
    fi
    if [[ "$diagnostic" = android-policy-console || "$diagnostic" = android-real-setup || "$diagnostic" = android-services* ]]; then
        boot_cmdline="$boot_cmdline console=ttyGS0,115200"
    fi
    if [[ "$diagnostic" = android-services* ]]; then
        # Preserve the early userspace failure even when init emits a burst.
        boot_cmdline="$boot_cmdline printk.devkmsg=on loglevel=8"
    fi
    fdtput -t s blob/dtb /chosen bootargs "$boot_cmdline"
fi
# Leave the Samsung ECT reservation at 0x90000000 intact.
sed -i 's/default 0x090000000 if SAMSUNG_T510/default 0x094000000 if SAMSUNG_T510/' board/Kconfig
make ARCH=aarch64 t510_defconfig
grep -Eix 'CONFIG_PAYLOAD_ENTRY=0x0?94000000' .config
grep -Eix 'CONFIG_RAMDISK_ENTRY=0x0?89000000' .config
make ARCH=aarch64 arch/aarch64/linker.lds
make ARCH=aarch64 -j "$(nproc)"
cp uniLoader "$run/uniLoader"
cp uniLoader.o "$run/uniLoader.elf"
cp blob/dtb "$run/embedded.dtb"
cp .config "$run/uniLoader.config"

# Legacy Android boot layout used by the postmarketOS device recipe.
export PYTHONPATH=$project/inputs/aosp-mkbootimg${PYTHONPATH:+:$PYTHONPATH}
mkbootimg --header_version 0 --pagesize 2048 --base 0x10000000 \
    --kernel "$run/uniLoader" --ramdisk "$run/initramfs.lzma" \
    --cmdline "$boot_cmdline" -o "$image"
unpack_bootimg --boot_img "$image" --out "$stage/unpacked"
cmp "$run/uniLoader" "$stage/unpacked/kernel"
cmp "$run/initramfs.lzma" "$stage/unpacked/ramdisk"
python3 "$project/ram-probe/verify-probe.py" "$run" "$image"
sha256sum "$image" "$run/Image" "$run/embedded.dtb" "$run/initramfs.lzma"
