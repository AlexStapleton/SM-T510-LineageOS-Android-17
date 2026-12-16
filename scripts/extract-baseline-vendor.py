#!/usr/bin/env python3
"""Reconstruct the ext4 vendor image from the verified November 28 T510 OTA."""

import argparse
import hashlib
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory
from zipfile import ZipFile


OTA_SHA256 = 'b07f129fbbee8feb404bfa99fc89b93c6bd55e2cc3bc3cd5797768f37078a36a'
BLOCK_SIZE = 4096
PARTITION_BYTES = 343932928


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('ota', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--brotli', default='brotli')
    args = parser.parse_args()
    with args.ota.open('rb') as source:
        if hashlib.file_digest(source, 'sha256').hexdigest() != OTA_SHA256:
            raise SystemExit('Unexpected baseline OTA SHA-256')
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with TemporaryDirectory(dir=args.output.parent) as work, ZipFile(args.ota) as ota:
        work = Path(work)
        header = ota.read('vendor.transfer.list').decode('ascii').splitlines()
        blocks = PARTITION_BYTES // BLOCK_SIZE
        if header[:4] != ['4', str(blocks), '0', '0'] or ota.getinfo('vendor.patch.dat').file_size:
            raise SystemExit('Expected a complete vendor image with zero patch data')
        compressed = work / 'vendor.new.dat.br'
        with ota.open('vendor.new.dat.br') as source, compressed.open('wb') as target:
            shutil.copyfileobj(source, target)
        data = work / 'vendor.new.dat'
        subprocess.run([args.brotli, '-d', '-o', str(data), str(compressed)], check=True)
        staged = work / 'vendor.img'
        with data.open('rb') as source, staged.open('w+b') as target:
            next_block = 0
            for line in header[4:]:
                verb, ranges = line.split()
                count, start, end = map(int, ranges.split(','))
                if verb != 'new' or count != 2 or start != next_block or not start < end <= blocks:
                    raise SystemExit(f'Unexpected transfer command {line!r}')
                remaining = (end - start) * BLOCK_SIZE
                while remaining:
                    chunk = source.read(min(remaining, 1024 * 1024))
                    if not chunk:
                        raise SystemExit('Truncated vendor payload')
                    target.write(chunk)
                    remaining -= len(chunk)
                next_block = end
            if next_block != blocks or source.read(1):
                raise SystemExit('Vendor payload does not match the physical partition size')
            target.seek(1080)
            if target.read(2) != b'\x53\xef':
                raise SystemExit('Expected an ext4 superblock')
            target.seek(0)
            digest = hashlib.file_digest(target, 'sha256').hexdigest()
        # Link only after all checks pass. An existing output is never replaced.
        args.output.hardlink_to(staged)
    print(f'{digest}  {args.output}')


if __name__ == '__main__':
    main()
