#!/usr/bin/env bash
set -euo pipefail
probe=$(realpath "$(dirname "$0")")
output=$(realpath -m "$2")
cd "$1"
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
out=out-smt510-mainline
product=$out/target/product/gta3xlwifi
crt=$out/soong/.intermediates/bionic/libc
tool=prebuilts/clang/host/linux-x86/clang-r596125
adapter=hardware/interfaces/graphics/composer/2.1/utils/hwc2onfbadapter
vndk=prebuilts/vndk/v30/arm64
flags=(--target=armv7a-linux-androideabi30 -march=armv8-a -mthumb -fPIC -O2 -nostdinc
       -fvisibility=hidden -I"$adapter/include" -Ihardware/libhardware/include_all
       -Isystem/core/libcutils/include -Isystem/core/libsync/include -Isystem/logging/liblog/include
       -I"$vndk/include/system/core/libsystem/include" -isystem bionic/libc/include
       -isystem bionic/libc/kernel/uapi -isystem bionic/libc/kernel/uapi/asm-arm
       -isystem bionic/libc/kernel/android/uapi -isystem "$tool/lib/clang/22/include")
private_fence=${SMT510_PRIVATE_FENCE:-0}
zero_copy=${SMT510_ZERO_COPY:-0}
if [[ ($private_fence == 1 || $zero_copy == 1) && ${SMT510_ATOMIC:-0} != 1 ]]; then
    echo 'SMT510_PRIVATE_FENCE=1 and SMT510_ZERO_COPY=1 require SMT510_ATOMIC=1' >&2
    exit 1
fi
if [[ ${SMT510_ATOMIC:-0} == 1 ]]; then
    flags+=(-DSMT510_ATOMIC)
    if [[ $private_fence == 1 ]]; then
        flags+=(-DSMT510_PRIVATE_FENCE)
    fi
    # Needs a kernel with linux-6.18-t510-simpledrm-xbgr.patch.
    if [[ $zero_copy == 1 ]]; then
        flags+=(-DSMT510_ZERO_COPY)
    fi
elif [[ ${SMT510_COPY_COMPARE:-0} == 1 ]]; then
    flags+=(-DSMT510_COPY_COMPARE)
fi
if [[ ${SMT510_CACHE_TEST:-0} == 1 ]]; then
    flags+=(-DSMT510_CACHE_TEST)
fi
"$tool/bin/clang" "${flags[@]}" -std=gnu11 -Wall -Werror -c "$probe/drm-composer.c" -o "$tmp/post.o"
# The legacy diagnostic is synchronous. Atomic posts return a DRM sync_file,
# unless SMT510_PRIVATE_FENCE keeps it inside the composer. That variant keeps
# AOSP's PresentFenceIsNotReliable capability and its -1 present fence.
capability_edit=(-e '/mCapabilities.insert(Capability::PresentFenceIsNotReliable);/d')
if [[ $private_fence == 1 ]]; then
    capability_edit=()
fi
sed -e '1i extern "C" int t510_power(int);' \
    -e '/^int32_t setPowerModeHook/,/^}/ { s@int32_t /\*mode\*/@int32_t mode@; s/return HWC2_ERROR_NONE;/return t510_power(mode) ? HWC2_ERROR_UNSUPPORTED : HWC2_ERROR_NONE;/; }' \
    "${capability_edit[@]}" \
    -e 's/dataspace != HAL_DATASPACE_UNKNOWN/dataspace != HAL_DATASPACE_UNKNOWN \&\& dataspace != HAL_DATASPACE_V0_SRGB/g' \
    -e 's/    adapter.postBuffer();/    if (!adapter.postBuffer()) return HWC2_ERROR_NO_RESOURCES;/' \
    "$adapter/HWC2OnFbAdapter.cpp" > "$tmp/adapter.cpp"
if [[ ${SMT510_ATOMIC:-0} == 1 && $private_fence != 1 ]]; then
    sed -i -e '1i extern "C" int t510_take_fence(void);' \
        -e 's/\*outPresentFence = -1;/\*outPresentFence = t510_take_fence();/' "$tmp/adapter.cpp"
    grep -Fq '*outPresentFence = t510_take_fence();' "$tmp/adapter.cpp"
fi
grep -q 'if (!adapter.postBuffer())' "$tmp/adapter.cpp"
grep -q 'return t510_power(mode)' "$tmp/adapter.cpp"
if [[ $private_fence == 1 ]]; then
    grep -Fq 'mCapabilities.insert(Capability::PresentFenceIsNotReliable);' "$tmp/adapter.cpp"
    grep -Fq '*outPresentFence = -1;' "$tmp/adapter.cpp"
else
    ! grep -q 'mCapabilities.insert(Capability::PresentFenceIsNotReliable)' "$tmp/adapter.cpp"
fi
cat >> "$tmp/adapter.cpp" <<'CPP'

extern "C" hw_device_t *create_adapter(framebuffer_device_t *fb) {
    return &(new android::HWC2OnFbAdapter(fb))->common;
}
CPP
"$tool/bin/clang++" -isystem "$vndk/include/external/libcxx/include" "${flags[@]}" -std=c++17 -fno-exceptions -fno-rtti \
    -c "$tmp/adapter.cpp" -o "$tmp/adapter.o"
"$tool/bin/clang++" --target=armv7a-linux-androideabi30 -shared -fuse-ld=lld -nostdlib \
    -Wl,-soname,hwcomposer.exynos7904.so,-z,defs,-z,now,-z,relro,--allow-shlib-undefined \
    "$crt/crtbegin_so/android_arm_armv8-a/crtbegin_so.o" "$tmp/"{post,adapter}.o \
    "$vndk/arch-arm-armv8-a/shared/vndk-sp/"{libc++,libhardware}.so \
    "$tool/lib/clang/22/lib/linux/libclang_rt.builtins-arm-android.a" \
    "$product/system/lib/"{liblog,libsync}.so "$product/apex/com.android.runtime/lib/bionic/"{libc,libm,libdl}.so \
    "$crt/crtend_so/android_arm_armv8-a/crtend_so.o" -o "$output"
readelf -hd --dyn-syms "$output" | grep -E 'Machine:|NEEDED| HMI$'
