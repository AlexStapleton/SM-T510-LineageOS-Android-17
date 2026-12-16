#!/usr/bin/env bash
# Compile-check the 6.18.66 board patch with the desktop kernel patch series.
# This is a host build check only. It does not stage Trustonic or Mali kbase,
# does not package Boot and its output must not be written to a tablet.
set -euo pipefail

project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
work=${1:-$project/build/desktop-kernel-check}
cd "$project"
grep ' inputs/linux-6.18.66.tar.xz$' configs/public-inputs.sha256 | sha256sum -c -

# Any order that applies gives the same tree (checked 16 December). pack-telemetry
# needs desktop first and cache-trace needs ion-dma-heap first.
series=(
    linux-6.18-desktop.patch
    linux-6.18-guarded-rpmb-dw-host-trace.patch
    linux-6.18-guarded-rpmb-mmc-internal.patch
    linux-6.18-guarded-rpmb-mmc-trace.patch
    linux-6.18-guarded-rpmb-pio.patch
    linux-6.18-guarded-service-logs.patch
    linux-6.18-t510-fb-panel-mode.patch
    linux-6.18-t510-g3d-providers.patch
    linux-6.18-t510-ion-dma-heap.patch
    linux-6.18-t510-pack-telemetry.patch
    linux-6.18-cache-trace.patch
    linux-6.18-t510-simpledrm-xbgr.patch
)

rm -rf -- "$work"
mkdir -p -- "$work"
tar -xJf inputs/linux-6.18.66.tar.xz -C "$work"
kernel=$work/linux-6.18.66
apply() {
    env "GIT_CEILING_DIRECTORIES=$work" git -C "$kernel" apply --check "$1"
    env "GIT_CEILING_DIRECTORIES=$work" git -C "$kernel" apply "$1"
    printf 'applied %s\n' "$(basename -- "$1")"
}
apply "$project/patches/linux-6.18.66-smt510.patch"
for name in "${series[@]}"; do
    apply "$project/patches/$name"
done

cd "$kernel"
export ARCH=arm64 CROSS_COMPILE=${CROSS_COMPILE:-aarch64-linux-gnu-}
cp "$project/configs/android-services-base.config" .config
scripts/config --enable ANDROID_BINDER_IPC --enable ANDROID_BINDERFS \
    --set-str ANDROID_BINDER_DEVICES 'binder,hwbinder,vndbinder' --enable CPUSETS_V1
scripts/kconfig/merge_config.sh -m .config "$project/configs/android17-network-preflight.config" >/dev/null
make olddefconfig >/dev/null
for flag in DRM_SIMPLEDRM SYNC_FILE ANDROID_BINDER_IPC; do
    grep -qx "CONFIG_$flag=y" .config
done
make -j "$(nproc)" Image exynos/exynos7904-t510-thermistor.dtb 2>&1 | tee "$work/build.log" >/dev/null
if grep -E 'warning:|error:' "$work/build.log"; then
    echo 'Compiler diagnostics found; see build.log' >&2
    exit 1
fi
sha256sum arch/arm64/boot/Image arch/arm64/boot/dts/exynos/exynos7904-t510-thermistor.dtb
