#!/usr/bin/env bash
# Run the composer post path under QEMU against a T510-shaped simpledrm.
#   run.sh <arm64 Image> <expect: pass|no-xbgr> [variant...]
# Variants: copy (SMT510_ATOMIC), zero-copy (SMT510_ATOMIC SMT510_ZERO_COPY),
# zero-copy-private (adds SMT510_PRIVATE_FENCE). A kernel without
# linux-6.18-t510-simpledrm-xbgr.patch should fail zero-copy with no-xbgr.
# Host needs aarch64-linux-gnu-gcc, qemu-system-aarch64, dtc and cpio.
set -euo pipefail
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
image=$(realpath -e -- "$1")
expect=$2
shift 2
variants=("${@:-copy zero-copy zero-copy-private}")
read -r -a variants <<< "${variants[*]}"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT

# Same geometry and format as the T510 simple-framebuffer node.
base=0x7e000000
size=0x8ca000
qemu=(qemu-system-aarch64 -M virt -cpu cortex-a53 -m 1024 -nographic -no-reboot)
"${qemu[@]}" -machine dumpdtb="$work/virt.dtb" >/dev/null
dtc -q -I dtb -O dts "$work/virt.dtb" > "$work/virt.dts"
python3 -I - "$work/virt.dts" "$base" "$size" <<'PY'
import sys, re
path, base, size = sys.argv[1], int(sys.argv[2], 16), int(sys.argv[3], 16)
s = open(path).read()
fb = f'''
		framebuffer@{base:x} {{
			compatible = "simple-framebuffer";
			reg = <0x0 {base:#x} {size:#x}>;
			width = <1200>;
			height = <1920>;
			stride = <4800>;
			format = "x8r8g8b8";
		}};
'''
reserved = f'''
	reserved-memory {{
		#address-cells = <0x02>;
		#size-cells = <0x02>;
		ranges;
		framebuffer@{base:x} {{
			reg = <0x0 {base:#x} 0x0 {size:#x}>;
			no-map;
		}};
	}};
'''
# Match the T510 /chosen: two address cells, one size cell and ranges, so
# the framebuffer reg translates. Subnodes must follow properties.
start = s.index('\n\tchosen {\n')
head = start + len('\n\tchosen {\n')
s = s[:head] + '\t\t#address-cells = <2>;\n\t\t#size-cells = <1>;\n\t\tranges;\n' + s[head:]
end = s.index('\n\t};', start)
s = s[:end] + fb.rstrip('\n') + s[end:]
s = s.rstrip()
assert s.endswith('};')
s = s[:-2] + reserved + '};\n'
open(path, 'w').write(s)
PY
dtc -q -I dts -O dtb -o "$work/t510fb.dtb" "$work/virt.dts"

status=0
for variant in "${variants[@]}"; do
    case $variant in
        copy) flags=(-DSMT510_ATOMIC) ;;
        zero-copy) flags=(-DSMT510_ATOMIC -DSMT510_ZERO_COPY) ;;
        zero-copy-private) flags=(-DSMT510_ATOMIC -DSMT510_ZERO_COPY -DSMT510_PRIVATE_FENCE) ;;
        *) echo "unknown variant $variant" >&2; exit 2 ;;
    esac
    root=$work/root-$variant
    mkdir -p "$root"
    aarch64-linux-gnu-gcc -static -O2 -std=gnu11 -Wall -Wextra -Wno-unused-parameter -Werror \
        -Wno-error=unused-function -D_LARGEFILE64_SOURCE -DSCANOUT_BASE="$base" "${flags[@]}" \
        -I"$here/include" "$here/harness.c" -o "$root/init" -lpthread -ldl 2>"$work/cc.log" || {
        cat "$work/cc.log" >&2; exit 1; }
    (cd "$root" && echo init | cpio -o -H newc --quiet | gzip -9 > "$work/init-$variant.cpio.gz")
    log=$work/$variant.log
    timeout 600 "${qemu[@]}" -kernel "$image" -dtb "$work/t510fb.dtb" \
        -initrd "$work/init-$variant.cpio.gz" \
        -append "console=ttyAMA0 rdinit=/init panic=-1" > "$log" 2>&1 || true
    grep -aE '^(TEST|T510DRM|ZERO_COPY_TEST)' "$log" | sed "s/^/[$variant] /"
    result=fail
    if grep -aq '^ZERO_COPY_TEST PASS' "$log"; then
        result=pass
    elif grep -aq 'XBGR8888 framebuffer failed' "$log" && grep -aq 'xbgr8888=0' "$log"; then
        result=no-xbgr
    fi
    want=$expect
    [[ $variant == copy ]] && want=pass
    if [[ $result == "$want" ]]; then
        echo "[$variant] result=$result as expected"
    else
        echo "[$variant] result=$result, expected $want" >&2
        tail -30 "$log" >&2
        status=1
    fi
done
exit $status
