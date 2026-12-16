#!/usr/bin/env bash
# Run in a staged Linux tree with the desktop and telemetry patches applied.
set -euo pipefail
src=$PWD
vendor=$(realpath "$1")
temp=$(mktemp -d)
trap 'rm -rf -- "$temp"' EXIT
git -C "$vendor" show 00e4b9481434f9b0b644925a9bb2feaf3940219d:arch/arm64/boot/dts/exynos/dtbo/battery_data_gta3xl_common.dtsi > "$temp/vendor.dtsi"
cd "$temp"
f=$src/drivers/power/supply/s2mu005_fg.c
dt=arch/arm64/boot/dts/exynos
d=$src/$dt/exynos7904-t510-thermistor.dts
cpp -nostdinc -I "$src/include" -I "$src/scripts/dtc/include-prefixes" -I "$src/$dt" -undef -D__DTS__ -x assembler-with-cpp "$d" |dtc -q -I dts -O dtb -o check.dtb
test "$(fdtget check.dtb /soc@0/i2c@13830000/fuel-gauge@3b io-channels)" = "$(fdtget check.dtb /soc@0/adc@120a0000 phandle) 1"
cat > test.c <<'EOF'
#include <errno.h>
#include <stdio.h>
#define ARRAY_SIZE(a) (sizeof(a)/sizeof(a[0]))
#define DIV_ROUND_CLOSEST(a,b) (((a)+(b)/2)/(b))
EOF
sed -n '/^static int t510_pack_temp/,/^}/p' "$f" >> test.c
echo 'int main(void){for(int i=0;i<4096;i++){int v=-999; t510_pack_temp(i,&v);printf("%d\n",v);}}' >> test.c
gcc -Wall -Werror test.c -o check
./check > result
python3 - <<'PY'
import re
s=open('vendor.dtsi').read()
def lut(name):
 return list(map(int,re.findall(r'-?\d+',s.split('battery,temp_table_'+name+' = <')[1].split('>;')[0])))
x,y=lut('adc'),lut('data')
v=list(map(int,open('result')))
assert len(v)==4096
for i,r in enumerate(v):
 if i<x[0] or i>x[-1]:
  assert r==-999
 else:
  j=next(j for j in range(1,len(x)) if i<=x[j])
  assert abs(r-(y[j-1]+(y[j]-y[j-1])*(i-x[j-1])/(x[j]-x[j-1])))<=0.500001
print('PASS all 4096 ADC inputs, 41 knots, ADC 2077 =',v[2077]/10,'C')
PY
