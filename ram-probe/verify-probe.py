import hashlib
import struct
import subprocess
import sys
from pathlib import Path


def check(condition, message):
    if not condition:
        raise SystemExit(message)


def fdt_cells(tree, node, prop):
    result = subprocess.check_output(["fdtget", "-t", "x", str(tree), node, prop], text=True)
    return [int(cell, 16) for cell in result.split()]


def dt_ranges(cells):
    check(len(cells) % 3 == 0, "Unexpected DT address and size cell count")
    for index in range(0, len(cells), 3):
        high, low, size = cells[index:index + 3]
        start = (high << 32) | low
        yield start, start + size


def overlaps(left, right):
    return left[0] < right[1] and right[0] < left[1]


def main():
    run = Path(sys.argv[1])
    tree = run / "embedded.dtb"
    initramfs = (run / "initramfs.lzma").read_bytes()
    kernel = (run / "Image").read_bytes()
    loader = (run / "uniLoader").read_bytes()
    boot_path = Path(sys.argv[2]) if len(sys.argv) > 2 else run / "boot-6.15-ram-probe.img"
    boot = boot_path.read_bytes()
    tree_offset = loader.find(tree.read_bytes())
    kernel_offset = loader.find(kernel)
    check(tree_offset > 0 and tree_offset % 4096 == 0, "Compiled DTB is missing or misaligned in uniLoader")
    check(kernel_offset > tree_offset and kernel_offset % 4096 == 0, "ARM64 Image is missing or misaligned in uniLoader")
    magic, kernel_size, _, ramdisk_size, _, second_size, _, _, page, version = struct.unpack_from("<8s9I", boot)
    check(magic == b"ANDROID!" and version == 0 and page == 2048, "Unexpected Android boot header")
    check(second_size == 0 and kernel_size == len(loader) and ramdisk_size == len(initramfs), "Unexpected boot payload sizes")
    ramdisk_offset = page + (len(loader) + page - 1) // page * page
    check(boot[page:page + kernel_size] == loader, "Packaged loader mismatch")
    check(boot[ramdisk_offset:ramdisk_offset + ramdisk_size] == initramfs, "Packaged initramfs mismatch")
    payload_id = hashlib.sha1(loader + struct.pack("<I", len(loader)) + initramfs + struct.pack("<II", len(initramfs), 0)).digest()
    check(boot[576:596] == payload_id, "Android boot ID mismatch")
    check(len(boot) % page == 0 and len(boot) <= 33554432, "Image exceeds the Boot partition or is not page-aligned")

    check(kernel[56:60] == b"ARM\x64", "Missing ARM64 Image magic")
    text_offset, runtime_size, flags = struct.unpack_from("<QQQ", kernel, 8)
    kernel_start = 0x94000000
    check((kernel_start - text_offset) % 0x200000 == 0, "ARM64 Image base is not 2 MiB aligned")
    check(runtime_size and flags & 8 and not flags & 1, "Unexpected ARM64 runtime size or placement flags")
    kernel_range = kernel_start, kernel_start + max(len(kernel), runtime_size)
    initrd_range = (fdt_cells(tree, "/chosen", "linux,initrd-start")[0],
                    fdt_cells(tree, "/chosen", "linux,initrd-end")[0])
    check(initrd_range == (0x89000000, 0x89000000 + len(initramfs)), "Initramfs handoff bounds mismatch")
    check(not overlaps(kernel_range, initrd_range), "Kernel overlaps initramfs")
    memory = tuple(dt_ranges(fdt_cells(tree, "/memory@80000000", "reg")))
    reserved = subprocess.check_output(["fdtget", "-l", str(tree), "/reserved-memory"], text=True).splitlines()
    for start, end in (kernel_range, initrd_range):
        check(any(start >= base and end <= limit for base, limit in memory), "Handoff region is outside usable RAM")
        for name in reserved:
            ranges = dt_ranges(fdt_cells(tree, f"/reserved-memory/{name}", "reg"))
            check(not any(overlaps((start, end), region) for region in ranges), f"Handoff region overlaps {name}")

    print(f"Boot image {len(boot):,} bytes of 33,554,432")
    print(f"Kernel memory {kernel_range[0]:#x}–{kernel_range[1]:#x}")
    print(f"Initramfs memory {initrd_range[0]:#x}–{initrd_range[1]:#x}")


if __name__ == "__main__":
    main()
