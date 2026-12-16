#!/usr/bin/env bash
set -euo pipefail

project=$1
run=$2
diagnostic=${3:-android-services}
network_config=${4:-}
source_dir=$project/build/linux-6.18.66
trustonic=false
full_apex=false
if [[ "$diagnostic" = android-services-apex || "$diagnostic" = android-services-netfilter ]]; then
    full_apex=true
fi
if [ "$diagnostic" = android-services-trustonic ] || $full_apex; then
    trustonic=true
fi
mkdir -p "$run"
cd "$source_dir"

export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
cp "$project/configs/android-services-base.config" .config
scripts/config --enable ANDROID_BINDER_IPC --enable ANDROID_BINDERFS \
    --set-str ANDROID_BINDER_DEVICES 'binder,hwbinder,vndbinder' \
    --set-str LOCALVERSION '-t510-android-services'
if [[ "$diagnostic" = android-services-loop || "$diagnostic" = android-services-tee ]] || $trustonic; then
    scripts/config --enable CPUSETS_V1
fi
if [ "$diagnostic" = android-services-tee ] || $trustonic; then
    test ! -e fs/smt510-tee-trace.h
    temporary=$(mktemp -d)
    cp fs/open.c fs/ioctl.c "$temporary/"
    restore_sources() {
        cp "$temporary/open.c" "$temporary/ioctl.c" fs/
        if [ -f "$temporary/dm-table.c" ]; then
            cp "$temporary/dm-table.c" drivers/md/dm-table.c
        fi
        if [ -f "$temporary/drivers.Kconfig" ]; then
            cp "$temporary/drivers.Kconfig" drivers/Kconfig
            cp "$temporary/drivers.Makefile" drivers/Makefile
            mv drivers/smt510-trustonic "$temporary/"
        fi
        rm -f fs/smt510-tee-trace.h "$temporary/open.c" "$temporary/ioctl.c"
    }
    trap restore_sources EXIT
    if $full_apex; then
        cp drivers/md/dm-table.c "$temporary/"
        trace_flags=(--trace-netd)
        if [[ ${SMT510_TRACE_MALI:-0} == 1 ]]; then
            trace_flags+=(--trace-mali)
        fi
        if [[ ${SMT510_TRACE_DISPLAY:-0} == 1 ]]; then
            trace_flags+=(--trace-display)
        fi
        python3 "$project/ram-probe/add-tee-trace.py" "${trace_flags[@]}"
        python3 "$project/ram-probe/limit-apex-dm.py"
    else
        python3 "$project/ram-probe/add-tee-trace.py"
    fi
fi
if $trustonic; then
    test ! -e drivers/smt510-trustonic
    cp drivers/Kconfig "$temporary/drivers.Kconfig"
    cp drivers/Makefile "$temporary/drivers.Makefile"
    cp -R "$project/inputs/trustonic-efbdbfa3/MobiCoreDriver" drivers/smt510-trustonic
    python3 "$project/ram-probe/port-trustonic-6.18.py" drivers/smt510-trustonic
    cat > drivers/smt510-trustonic/Kconfig <<'EOF'
config TRUSTONIC_TEE
	bool "SM-T510 Trustonic TEE diagnostic driver"
	depends on ARM64 && OF && DMA_SHARED_BUFFER
EOF
    printf '\nsource "drivers/smt510-trustonic/Kconfig"\n' >> drivers/Kconfig
    printf '\nobj-$(CONFIG_TRUSTONIC_TEE) += smt510-trustonic/\n' >> drivers/Makefile
    printf '\nccflags-y += -DCONFIG_SOC_EXYNOS7885 -DCONFIG_TRUSTONIC_TEE_LPAE\n' >> drivers/smt510-trustonic/Makefile
    scripts/config --enable TRUSTONIC_TEE
fi
netfilter=(
    IPV6 NETFILTER_XTABLES NETFILTER_XTABLES_LEGACY NF_CONNTRACK NF_NAT
    IP_NF_IPTABLES_LEGACY IP_NF_IPTABLES IP_NF_FILTER IP_NF_MANGLE IP_NF_RAW IP_NF_NAT
    IP6_NF_IPTABLES_LEGACY IP6_NF_IPTABLES IP6_NF_FILTER IP6_NF_MANGLE IP6_NF_RAW IP6_NF_NAT
    IP_NF_TARGET_REJECT IP6_NF_TARGET_REJECT
    IP_NF_TARGET_MASQUERADE IP6_NF_TARGET_MASQUERADE
    NETFILTER_XT_MATCH_OWNER NETFILTER_XT_MATCH_COMMENT NETFILTER_XT_MARK
    NETFILTER_XT_MATCH_CONNTRACK NETFILTER_XT_CONNMARK NETFILTER_XT_MATCH_LIMIT
    NETFILTER_XT_TARGET_LOG NETFILTER_XT_TARGET_IDLETIMER
)
if [ "$diagnostic" = android-services-netfilter ]; then
    for flag in "${netfilter[@]}"; do
        scripts/config --enable "$flag"
    done
fi
if [[ -n "$network_config" ]]; then
    scripts/kconfig/merge_config.sh -m .config "$network_config"
fi
make olddefconfig
if [[ -n "$network_config" ]]; then
    while IFS= read -r option; do
        if [[ "$option" == CONFIG_*=y ]]; then
            grep -Fxq "$option" .config || { printf 'Missing %s\n' "$option" >&2; exit 1; }
        fi
    done < "$network_config"
fi
for flag in ANDROID_BINDER_IPC ANDROID_BINDERFS U_SERIAL_CONSOLE \
    CGROUP_DEVICE SECCOMP_FILTER SECURITY_SELINUX NET_NS IPC_NS; do
    grep -qx "CONFIG_$flag=y" .config
done
if [[ "$diagnostic" = android-services-loop || "$diagnostic" = android-services-tee ]] || $trustonic; then
    grep -qx 'CONFIG_CPUSETS_V1=y' .config
fi
if $trustonic; then
    grep -qx 'CONFIG_TRUSTONIC_TEE=y' .config
fi
if $full_apex; then
    grep -qx 'CONFIG_DM_VERITY=y' .config
fi
if [ "$diagnostic" = android-services-netfilter ]; then
    for flag in "${netfilter[@]}"; do
        if ! grep -qx "CONFIG_$flag=y" .config; then
            printf 'Missing built-in firewall option CONFIG_%s\n' "$flag" >&2
            exit 1
        fi
    done
fi
grep -Fx 'CONFIG_ANDROID_BINDER_DEVICES="binder,hwbinder,vndbinder"' .config
cp .config "$run/kernel.config"
make -j "$(nproc)" Image exynos/exynos7904-t510-thermistor.dtb
cp arch/arm64/boot/Image "$run/Image"
cp arch/arm64/boot/dts/exynos/exynos7904-t510-thermistor.dtb "$run/exynos7904-t510.dtb"
cp "$project/inputs/busybox-arm64" "$run/"
make -s kernelrelease > "$run/kernel-release.txt"
bash "$project/ram-probe/package-probe.sh" "$project" "$run" 6.18 "$diagnostic"
