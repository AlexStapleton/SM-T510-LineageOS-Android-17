#!/usr/bin/env bash
set -euo pipefail

probe=$(realpath "$(dirname "$0")")
checkout=$(realpath "${1:?Pass the Lineage build directory}")
evidence=$(realpath "${2:?Pass the evidence directory}")
root=$checkout/kernel-build
before=$root/runs/kbase-guarded-display-present
after=$root/runs/kbase-guarded-drm-pattern
manifest=$checkout/artifacts/cgroup-retest/matched-files.sha256
stage=$(mktemp -d "$root/build/drm-pattern.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
mkdir -p "$stage/rootfs" "$after" "$evidence"

printf '%s  %s\n' 800647096aa542b89dbd6faec1dca1c8de91e9071c4213e9af73f0b79bfa9e6c \
    "$before/initramfs.lzma" | sha256sum -c -
(
    cd "$stage/rootfs"
    xz --format=lzma -dc "$before/initramfs.lzma" | cpio -idmu --quiet --no-absolute-filenames
    test ! -e bin/drm-pattern
    aarch64-linux-gnu-gcc -std=gnu11 -Wall -Wextra -Werror -static -s -O2 \
        "$probe/drm-pattern.c" -o bin/drm-pattern
    LC_ALL=C find . -print0 | LC_ALL=C sort -z |
        cpio --null --create --format=newc --owner=0:0 --reproducible --quiet
) | xz --format=lzma -6 > "$stage/with-pattern.lzma"

export SMT510_PREBUILT_INITRAMFS=$stage/with-pattern.lzma
export SMT510_PREBUILT_INITRAMFS_SHA256=$(sha256sum "$SMT510_PREBUILT_INITRAMFS" | cut -d' ' -f1)
export SMT510_SERIAL_ONLY_CONSOLE=1
cp "$before"/{Image,exynos7904-t510.dtb,busybox-arm64,kernel-release.txt,kernel.config} "$after/"
bash "$probe/package-probe.sh" "$root" "$after" 6.18 android-services-netfilter "$manifest"
cmp "$before/Image" "$after/Image"
cp "$before/embedded.dtb" "$stage/expected.dtb"
fdtput -t x "$stage/expected.dtb" /chosen linux,initrd-end \
    "$(fdtget -t x "$after/embedded.dtb" /chosen linux,initrd-end)"
diff -u <(dtc -q -I dtb -O dts -s "$stage/expected.dtb") \
    <(dtc -q -I dtb -O dts -s "$after/embedded.dtb")
cp "$after/boot-6.18-ram-probe.img" "$evidence/"
(cd "$evidence" && sha256sum boot-6.18-ram-probe.img > boot.sha256)
