#!/usr/bin/env bash
set -eo pipefail

project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
top=$(realpath -e -- "${1:?Pass the synced LineageOS checkout}")
vendor=$(realpath -e -- "${2:?Pass the verified baseline vendor image}")
repo_launcher=$(realpath -e -- "${3:?Pass the repo launcher path}")
jobs=${JOBS:-4}
pinned_manifest=4843590fdd7a4eff6b0e97f68643cffce352b3dd

cd "$top"
exec 9>.repo/smt510-mainline-build.lock
flock -n 9 || { echo 'A SM-T510 system build is already running' >&2; exit 1; }
if [[ $(git -C .repo/manifests rev-parse HEAD) != "$pinned_manifest" ]]; then
    echo 'The source checkout does not use the pinned LineageOS manifest' >&2
    exit 1
fi
checked_out=$(python3 "$repo_launcher" list | wc -l)
expected=$(python3 "$repo_launcher" list -a | wc -l)
if [[ "$checked_out" -ne "$expected" ]]; then
    printf 'Source checkout is incomplete (%s of %s projects)\n' "$checked_out" "$expected" >&2
    exit 1
fi
python3 "$repo_launcher" manifest -r -o "$top/.repo/smt510-platform-pins.xml"

# Repo can leave LFS pointers in the checkout. Verify both WebView APKs before
# starting Android compilation, using their content hashes from the pinned Git trees.
for abi in arm arm64; do
    webview="external/chromium-webview/prebuilt/$abi"
    pointer=$(git -C "$webview" show HEAD:webview.apk)
    digest=$(sed -n 's/^oid sha256:\([[:xdigit:]]\{64\}\)$/\1/p' <<< "$pointer")
    if [[ -z "$digest" ]]; then
        printf 'No pinned WebView LFS digest for %s\n' "$abi" >&2
        exit 1
    fi
    if ! printf '%s  %s\n' "$digest" "$webview/webview.apk" | sha256sum --check --status; then
        git -C "$webview" lfs pull --include=webview.apk --exclude=''
    fi
    printf '%s  %s\n' "$digest" "$webview/webview.apk" | sha256sum -c -
done

python3 "$project/scripts/stage-mainline-product.py" "$top"
apply_patch_once() {
    local checkout=$1 patch=$2
    shift 2
    if ! git -C "$checkout" apply --reverse --check "$@" "$patch" 2>/dev/null; then
        git -C "$checkout" apply "$@" "$patch"
    fi
}
# Soong checks the legacy helper even though this product does not package it.
apply_patch_once external/boringssl "$project/patches/boringssl-recovery-helper-visibility.patch"
apply_patch_once system/core "$project/patches/android-mainline-first-stage-init.patch"
apply_patch_once build/make "$project/patches/android-mainline-vintf-policy30.patch"
# The retained Android 11 vendor still needs the pinned VNDK 30 snapshot at runtime.
apply_patch_once packages/modules/vndk "$project/patches/android-mainline-vndk30-apex.patch"
if [[ -n ${SMT510_SOONG_GOMEMLIMIT:-} ]]; then
    apply_patch_once build/soong "$project/patches/soong-build-memory-limit.patch"
fi

# The retained Android 11 vendor needs the exact published compatibility data.
# Apply only the mapping, tests and HIDL audio files from the legacy port.
compat_dir="$top/.repo/smt510-vendor-compat"
compat_url=https://raw.githubusercontent.com/oddhap/android_build_samsung_gta3xlwifi/4b950f67dec5f21fb3a9b2d75ae5e95d17be0bad/lineage-24.0/snapshots/port-20261118-29/patches
mkdir -p "$compat_dir"
fetch_compat_patch() {
    local name=$1 digest=$2 path="$compat_dir/$1"
    if [[ ! -e "$path" ]]; then
        curl --fail --silent --show-error --location --retry 2 "$compat_url/$name" --output "$path.download"
        printf '%s  %s\n' "$digest" "$path.download" | sha256sum -c -
        mv -- "$path.download" "$path"
    fi
    printf '%s  %s\n' "$digest" "$path" | sha256sum -c -
}
fetch_compat_patch system_sepolicy.patch d48fafa939d80b22ee69e8620d0ed78e3c1567eefb4b833d8fbe849945bba771
fetch_compat_patch device_lineage_sepolicy.patch eb327ec19fe1ab8bc9c0a98c860cff4a56e638d26e2148b5ae1092678ac04585
fetch_compat_patch frameworks_av.patch 473a6d88eab497214c6e2851690712c9569dc7bd366f06bcae1700786f95db96
fetch_compat_patch frameworks_base.patch 627882bda26eb78a33edd12c4af5761b302d2aa9c6418652f7dd2f8ce74e00a9
apply_patch_once system/sepolicy "$compat_dir/system_sepolicy.patch" \
    --include=compat/Android.bp '--include=private/compat/30.0/*' \
    '--include=prebuilts/api/30.0/*' --include=treble_sepolicy_tests_for_release/Android.bp
apply_patch_once system/sepolicy "$compat_dir/system_sepolicy.patch" \
    --include=private/hal_health.te --include=private/llkd.te \
    --include=private/su.te --include=public/te_macros
apply_patch_once device/lineage/sepolicy "$compat_dir/device_lineage_sepolicy.patch"
apply_patch_once frameworks/av "$compat_dir/frameworks_av.patch"
apply_patch_once frameworks/base "$compat_dir/frameworks_base.patch" \
    --include=media/java/android/media/AudioHalVersionInfo.java

printf '%s  %s\n' '2b0832168038a14028ecfb7486f1ecb4a5a1094bed911385ea9f8c525c8079b7' "$vendor" | sha256sum -c -
prebuilt=device/samsung/gta3xlwifi/prebuilt/vendor.img
if [[ -e "$prebuilt" ]]; then
    cmp "$vendor" "$prebuilt"
else
    install -D -m 644 "$vendor" "$prebuilt"
fi

export OUT_DIR=out-smt510-mainline
source build/envsetup.sh
lunch lineage_gta3xlwifi_mainline aosp_current userdebug
m -j"$jobs" systemimage vendorimage
for artifact in system.img vendor.img; do
    test -s "$ANDROID_PRODUCT_OUT/$artifact"
done
cmp "$vendor" "$ANDROID_PRODUCT_OUT/vendor.img"
sha256sum "$ANDROID_PRODUCT_OUT"/{system,vendor}.img
