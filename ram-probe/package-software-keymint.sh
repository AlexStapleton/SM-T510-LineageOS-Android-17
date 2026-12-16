#!/usr/bin/env bash
set -euo pipefail

probe=$(realpath "$(dirname "$0")")
checkout=$(realpath "${1:?Pass the Lineage build directory}")
payload=$(realpath "${2:?Pass the staged KeyMint payload directory}")
evidence=$(realpath "${3:?Pass the evidence directory}")
system_libraries=${4:-}
guard_options=()
cd "$checkout"
root=$checkout/kernel-build
baseline=$root/runs/kbase-guarded-systemserver-srpmbcount
output=$root/runs/kbase-guarded-software-keymint
system=$checkout/artifacts/vndk30-system-verified.raw.img
vendor=$checkout/artifacts/vendor.img
manifest=$checkout/artifacts/cgroup-retest/matched-files.sha256
secilc=$checkout/platform/out-smt510-mainline/host/linux-x86/bin/secilc
mkdir -p "$output"
stage=$(mktemp -d "$root/build/software-keymint.XXXXXX")
trap 'rm -rf -- "$stage"' EXIT
mkdir "$stage/rootfs" "$stage/files"

printf '%s  %s\n' \
    1d6fa2524a9255d23573f97dd31432e04132cc31bd7b229ac925188d742fafb2 "$baseline/initramfs.lzma" \
    2b0832168038a14028ecfb7486f1ecb4a5a1094bed911385ea9f8c525c8079b7 "$vendor" | sha256sum -c -
(cd "$stage/rootfs" && xz --format=lzma -dc "$baseline/initramfs.lzma" |
    cpio -idmu --no-absolute-filenames --quiet)
cmp "$manifest" "$stage/rootfs/etc/smt510-system.sha256"

install -m 0755 "$payload/keymint" "$stage/files/keymint"
install -d -m 0755 "$stage/files/lib64"
if [[ -n "$system_libraries" ]]; then
    install -m 0644 "$system_libraries/lib/libmeminfo.so" "$stage/files/libmeminfo32.so"
    install -m 0644 "$system_libraries/lib64/libmeminfo.so" "$stage/files/libmeminfo64.so"
    guard_options+=(-DANDROID_OPTIONAL_GPU_ACCOUNTING)
fi
for library in "$payload"/lib64/*.so; do
    [[ -f "$library" ]] || continue
    install -m 0644 "$library" "$stage/files/lib64/"
done
debugfs -R "dump /etc/vintf/manifest.xml $stage/files/manifest.xml" "$vendor"
python3 "$probe/software-keymint-manifest.py" "$stage/files/manifest.xml"
cat > "$stage/files/keymint.rc" <<'RC'
service vendor.keymint-default /vendor/bin/hw/android.hardware.keymaster@4.0-service
    class early_hal
    user nobody
    stdio_to_kmsg
    interface aidl android.hardware.security.keymint.IKeyMintDevice/default
    interface aidl android.hardware.security.keymint.IRemotelyProvisionedComponent/default
    interface aidl android.hardware.security.secureclock.ISecureClock/default
    interface aidl android.hardware.security.sharedsecret.ISharedSecret/default

on property:init.svc.vendor.keymint-default=running
    write /dev/kmsg "SMT510_SOFTWARE_KEYMINT: init started vendor.keymint-default"
RC

bash "$probe/../scripts/verify-mainline-policy.sh" "$system" "$vendor" "$secilc" "$stage/policy"
cat "$stage/policy/plat.cil" "$probe/software-keymint.cil" > "$stage/files/plat_sepolicy.cil"
(
    cd "$stage/policy"
    "$secilc" -v -m -M true -G -c 30 -o "$stage/keymint.policy" -f /dev/null \
        "$stage/files/plat_sepolicy.cil" plat-map.cil plat-compat.cil \
        system-ext.cil system-ext-map.cil system-ext-compat.cil \
        product.cil product-map.cil vendor-public.cil vendor.cil
) > "$evidence/policy-check.log" 2>&1

# Use the pinned labels and make the overlay independently read-only.
image=$stage/rootfs/etc/smt510-keymint.ext4
size=$(du --apparent-size -s -B 1 "$stage/files" | cut -f1)
truncate -s "$(( ((size + 1048575) / 1048576 + 2) * 1048576 ))" "$image"
mke2fs -q -F -t ext4 -O ^has_journal -d "$stage/files" "$image"
label_file() {
    local path=$1 label=$2
    printf 'u:object_r:%s:s0\0' "$label" > "$stage/label"
    debugfs -w -R "set_inode_field /$path uid 0" "$image"
    debugfs -w -R "set_inode_field /$path gid 0" "$image"
    debugfs -w -R "ea_set -f $stage/label /$path security.selinux" "$image"
    debugfs -R "ea_get -f $stage/readback /$path security.selinux" "$image"
    cmp "$stage/label" "$stage/readback"
    if [[ -f "$stage/files/$path" ]]; then
        debugfs -R "cat /$path" "$image" | cmp "$stage/files/$path" -
    fi
}
label_file keymint hal_keymaster_default_exec
label_file keymint.rc vendor_configs_file
label_file manifest.xml vendor_configs_file
label_file plat_sepolicy.cil sepolicy_file
label_file lib64 vendor_file
if [[ -n "$system_libraries" ]]; then
    label_file libmeminfo32.so system_lib_file
    label_file libmeminfo64.so system_lib_file
fi
for library in "$stage/files"/lib64/*.so; do
    [[ -f "$library" ]] || continue
    label_file "lib64/${library##*/}" vendor_file
done

aarch64-linux-gnu-gcc -Wall -Wextra -Werror -O2 -static -s \
    -DANDROID_SECOND_STAGE -DANDROID_APEX_LOOP -DANDROID_TEE_TRACE -DANDROID_FULL_APEX \
    -DANDROID_MATCHED_ROM -DANDROID_LEGACY_GRALLOC -DANDROID_ION_LABEL -DANDROID_FMQ_MEMFD \
    -DANDROID_RAM_METADATA -DANDROID_RAM_PERSISTENT -DANDROID_SOFTWARE_KEYMINT \
    "${guard_options[@]}" \
    "$probe/android-init-guard.c" -o "$stage/rootfs/bin/android-init-guard"
(
    cd "$stage/rootfs"
    LC_ALL=C find . -print0 | LC_ALL=C sort -z |
        cpio --null --create --format=newc --owner=0:0 --reproducible
) | xz --format=lzma -6 > "$stage/software-keymint.lzma"
export SMT510_PREBUILT_INITRAMFS=$stage/software-keymint.lzma
export SMT510_PREBUILT_INITRAMFS_SHA256=$(sha256sum "$SMT510_PREBUILT_INITRAMFS" | cut -d' ' -f1)
cp "$baseline"/{Image,exynos7904-t510.dtb,busybox-arm64,kernel-release.txt,kernel.config} "$output/"
bash "$probe/package-probe.sh" "$root" "$output" 6.18 android-services-netfilter "$manifest"
cmp "$baseline/Image" "$output/Image"
cp "$baseline/embedded.dtb" "$stage/expected.dtb"
fdtput -t x "$stage/expected.dtb" /chosen linux,initrd-end \
    "$(fdtget -t x "$output/embedded.dtb" /chosen linux,initrd-end)"
cmp "$stage/expected.dtb" "$output/embedded.dtb"
boot=$output/boot-6.18-ram-probe.img
test "$(stat -c %s "$boot")" -le 33554432
cp "$boot" "$evidence/boot-6.18-software-keymint-guarded.img"
(cd "$evidence" && sha256sum boot-6.18-software-keymint-guarded.img > boot.sha256)
