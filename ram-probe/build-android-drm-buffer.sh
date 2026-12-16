#!/usr/bin/env bash
set -euo pipefail
probe=$(realpath "$(dirname "$0")")
platform=$(realpath "${1:?Pass the Android source directory}")
output=$(realpath "${2:?Pass the output binary path}")
cd "$platform"
out=out-smt510-mainline
product=$out/target/product/gta3xlwifi
crt=$out/soong/.intermediates/bionic/libc
variant=android_vendor_arm64_armv8-a
bionic=bionic/libc
nativewindow=frameworks/native/libs/nativewindow/include
clang=prebuilts/clang/host/linux-x86/clang-r596125/bin/clang
probe_defines=(-DSMT510_ANDROID_BUFFER)
probe_libs=("$product/system/lib64/libnativewindow.so")
if [[ ${SMT510_LIVE_UI:-0} = 1 ]]; then
    probe_defines=(-DSMT510_LIVE_UI)
    probe_libs=()
fi
if [[ ${SMT510_COMPARE_UI:-0} = 1 ]]; then
    [[ ${SMT510_LIVE_UI:-0} = 1 ]]
    probe_defines+=(-DSMT510_COMPARE_UI)
fi

"$clang" --target=aarch64-linux-android30 -fuse-ld=lld -std=gnu11 -Wall -Wextra -Werror \
    -O2 -fPIE -pie -nostdlib -nostdinc "${probe_defines[@]}" \
    -isystem "$bionic/include" -isystem "$bionic/kernel/uapi" \
    -isystem "$bionic/kernel/uapi/asm-arm64" -isystem "$bionic/kernel/android/uapi" \
    -isystem "$nativewindow" -isystem frameworks/native/libs/arect/include \
    -isystem system/core/libcutils/include \
    -isystem "$("$clang" -print-resource-dir)/include" \
    -Wl,--dynamic-linker,/system/bin/linker64 -Wl,--allow-shlib-undefined -Wl,-z,now,-z,relro \
    "$crt/crtbegin_dynamic/$variant/crtbegin_dynamic.o" "$probe/drm-pattern.c" \
    "${probe_libs[@]}" \
    "$product/apex/com.android.runtime/lib64/bionic/libc.so" \
    "$crt/crtend_android/$variant/crtend_android.o" -o "$output"
readelf -h -d -l "$output" | grep -E 'Machine:|NEEDED|program interpreter'
