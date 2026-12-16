#!/usr/bin/env python3
"""Stage the vendor build of the software KeyMint reference and its ELF dependencies."""

import hashlib
import re
import shutil
import subprocess
import sys
from pathlib import Path


def needed(path):
    header = subprocess.check_output(["readelf", "-h", "-d", path], text=True)
    if not re.search(r"Machine:\s+AArch64", header):
        raise ValueError(f"Unexpected ELF architecture for {path}")
    return re.findall(r"\(NEEDED\).*?\[([^\]]+)\]", header)


def main():
    vendor, output, patchelf = map(Path, sys.argv[1:])
    service = "android.hardware.security.keymint-service"
    # Runtime and LL-NDK libraries come from the pinned Android runtime.
    platform = {
        "libbinder_ndk.so", "libc.so", "libdl.so", "liblog.so", "libm.so",
        "libvndksupport.so",
    }
    staged = {}
    pending = [vendor / "bin" / "hw" / service]
    while pending:
        path = pending.pop()
        if path.name in staged:
            continue
        dependencies = needed(path)
        staged[path.name] = path
        print(f"{path.name}: {', '.join(dependencies)}")
        pending.extend(vendor / "lib64" / name for name in dependencies if name not in platform)

    (output / "lib64").mkdir(parents=True)
    for name, source in sorted(staged.items()):
        target = output / "keymint" if name == service else output / "lib64" / name
        shutil.copyfile(source, target)
        references = needed(source)
        # SELinux transitions can suppress LD_LIBRARY_PATH in bionic.
        subprocess.run([patchelf, "--set-rpath", "/vendor/lost+found", target], check=True)
        if needed(target) != references:
            raise ValueError(f"ELF dependencies changed for {target}")
        with target.open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
        print(f"{digest}  {target.relative_to(output)}")


if __name__ == "__main__":
    main()
