#!/usr/bin/env bash
set -euo pipefail

system=$(realpath -e -- "${1:?Pass the raw System image}")
vendor=$(realpath -e -- "${2:?Pass the raw Vendor image}")
secilc=$(realpath -e -- "${3:?Pass the Android host secilc binary}")
output=${4:?Pass a new directory for the policy evidence}
platform_override=${5:-}
if [[ -n "$platform_override" ]]; then
    platform_override=$(realpath -e -- "$platform_override")
fi
mkdir -- "$output"
cd "$output"

version=$(debugfs -R 'cat /etc/selinux/plat_sepolicy_vers.txt' "$vendor" 2>/dev/null)
if [[ "$version" != 30.0 ]]; then
    printf 'Unexpected Samsung vendor policy version: %s\n' "$version" >&2
    exit 1
fi

extract() {
    local image=$1 path=$2 name=$3
    debugfs -R "dump $path $name" "$image" >/dev/null 2>>debugfs.log
    test -f "$name" || { printf 'Missing policy file %s\n' "$path" >&2; exit 1; }
}

extract "$system" /system/etc/selinux/plat_sepolicy.cil plat.cil
extract "$system" /system/etc/selinux/mapping/30.0.cil plat-map.cil
extract "$system" /system/etc/selinux/mapping/30.0.compat.cil plat-compat.cil
extract "$system" /system/system_ext/etc/selinux/system_ext_sepolicy.cil system-ext.cil
extract "$system" /system/system_ext/etc/selinux/mapping/30.0.cil system-ext-map.cil
extract "$system" /system/system_ext/etc/selinux/mapping/30.0.compat.cil system-ext-compat.cil
extract "$system" /system/product/etc/selinux/product_sepolicy.cil product.cil
extract "$system" /system/product/etc/selinux/mapping/30.0.cil product-map.cil
extract "$vendor" /etc/selinux/plat_pub_versioned.cil vendor-public.cil
extract "$vendor" /etc/selinux/vendor_sepolicy.cil vendor.cil
test -s plat.cil && test -s plat-map.cil && test -s vendor-public.cil && test -s vendor.cil

# Match the pinned init's binary policy format and retain neverallow checking.
if ! "$secilc" -v -m -M true -G -c 30 -o combined.policy -f /dev/null \
        "${platform_override:-plat.cil}" plat-map.cil plat-compat.cil system-ext.cil system-ext-map.cil \
        system-ext-compat.cil product.cil product-map.cil vendor-public.cil vendor.cil \
        >strict.log 2>&1; then
    cat strict.log >&2
    exit 1
fi
sha256sum combined.policy
