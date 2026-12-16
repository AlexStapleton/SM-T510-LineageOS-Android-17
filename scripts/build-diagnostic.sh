#!/usr/bin/env bash
set -euo pipefail

project=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
run=${1:-$project/runs/android-netfilter}
network_config=${2:-}
if [[ -n "$network_config" ]]; then
    network_config=$(realpath -e -- "$network_config")
fi
mkdir -p -- "$run" "$project/build"
run=$(cd -- "$run" && pwd)
exec 9>"$project/build/.build.lock"
flock -n 9 || { echo 'A diagnostic build is already running' >&2; exit 1; }

cd "$project"
sha256sum -c configs/public-inputs.sha256
test -s inputs/busybox-arm64
python3 scripts/fetch-trustonic.py

kernel=$project/build/linux-6.18.66
patch=$project/patches/linux-6.18.66-smt510.patch
if [ ! -d "$kernel" ]; then
    tar -xJf inputs/linux-6.18.66.tar.xz -C build
fi
kernel_git=(env "GIT_CEILING_DIRECTORIES=$project/build" git -C "$kernel")
if ! "${kernel_git[@]}" apply --reverse --check "$patch" >/dev/null 2>&1; then
    "${kernel_git[@]}" apply --check "$patch"
    "${kernel_git[@]}" apply "$patch"
fi
bash ram-probe/build-android-services-6.18.sh "$project" "$run" android-services-netfilter "$network_config"
