#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
    printf 'Usage: %s /path/to/pinned-samsung-kernel-checkout\n' "$0" >&2
    exit 2
fi

checkout=$1
driver=drivers/gpu/arm/b_r26p0
expected=00e4b9481434f9b0b644925a9bb2feaf3940219d
patch_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../patches" && pwd -P)
actual=$(git -C "$checkout" rev-parse HEAD)
if [[ $actual != "$expected" ]]; then
    printf 'Mali source revision %s does not match %s\n' "$actual" "$expected" >&2
    exit 1
fi

series=(
    mali-r26p0-linux-6.18-kbuild.patch
    mali-r26p0-samsung-power-header.patch
    mali-r26p0-linux-6.18-fence-close.patch
    mali-r26p0-linux-6.18-file-and-remove.patch
    mali-r26p0-linux-6.18-memory-opp.patch
    mali-r26p0-linux-6.18-pmu-regmap.patch
    mali-r26p0-linux-6.18-timers.patch
    mali-r26p0-linux-6.18-fence-ops.patch
    mali-r26p0-linux-6.18-pool-shrinker.patch
    mali-r26p0-linux-6.18-remote-memory.patch
    mali-r26p0-linux-6.18-firmware-timeline.patch
    mali-r26p0-linux-6.18-vma.patch
)

for name in "${series[@]}"; do
    patch="$patch_dir/$name"
    if git -C "$checkout" apply --directory="$driver" --reverse --check "$patch" 2>/dev/null; then
        printf 'Already applied %s\n' "$name"
        continue
    fi
    git -C "$checkout" apply --directory="$driver" --check --whitespace=error "$patch"
    git -C "$checkout" apply --directory="$driver" --whitespace=error "$patch"
    printf 'Applied %s\n' "$name"
done
