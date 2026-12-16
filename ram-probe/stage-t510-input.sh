#!/usr/bin/env bash
# Stage in an isolated 6.18.66 tree after desktop and pack telemetry.
set -euo pipefail
src=$(realpath "$(dirname "$0")")
dt=arch/arm64/boot/dts/exynos/exynos7904-t510-thermistor.dts
dir=drivers/power/supply
grep -q 't510_pack_temp' "$dir/s2mu005_fg.c"
grep -q '^CONFIG_BATTERY_S2MU005_FG=y$' .config
grep -q '^CONFIG_EXYNOS_ADC=y$' .config
if grep -Eq '^CONFIG_CHARGER_S2MU005[^=]*=[ym]' .config; then
    echo "Conflicting S2MU005 controller" >&2
    exit 1
fi
install -m 0644 "$src/t510-input.c" "$dir/t510-input.c"
if ! grep -q 't510-input.o' "$dir/Makefile"; then
    printf '\nobj-y += t510-input.o\n' >> "$dir/Makefile"
fi
if ! grep -q 'samsung,s2mu005-t510-input' "$dt"; then
    cat >> "$dt" <<'EOF'

&i2c_1 {
	status = "okay";

	usb-input@3d {
		compatible = "samsung,s2mu005-t510-input";
		reg = <0x3d>;
	};
};
EOF
fi
export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
make -j2 drivers/power/supply/t510-input.o drivers/power/supply/s2mu005_fg.o exynos/exynos7904-t510-thermistor.dtb
blob=${dt%.dts}.dtb
bus=/soc@0/i2c@13840000
test "$(fdtget "$blob" "$bus" status)" = okay
test "$(fdtget -t x "$blob" "$bus/usb-input@3d" reg)" = 3d
test "$(fdtget -l "$blob" "$bus" |grep -c '@3d$')" = 1
test "$(fdtget "$blob" "$bus/usb-input@3d" compatible)" = samsung,s2mu005-t510-input
test "$(fdtget "$blob" /soc@0/i2c@13830000/fuel-gauge@3b io-channels)" = "$(fdtget "$blob" /soc@0/adc@120a0000 phandle) 1"
if aarch64-linux-gnu-nm -u "$dir/t510-input.o" | grep -Eq 'write|regmap|i2c_transfer|i2c_master_send'; then
    echo "Unexpected write dependency" >&2
    exit 1
fi
echo 'PASS ARM64 input, gauge, ADC and device tree. No Boot image generated.'
