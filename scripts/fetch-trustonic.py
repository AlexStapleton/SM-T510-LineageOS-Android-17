#!/usr/bin/env python3
"""Fetch and verify only the pinned Trustonic files used by the build."""

from concurrent.futures import ThreadPoolExecutor
from hashlib import sha1
from pathlib import Path, PurePosixPath
from urllib.request import urlopen


project = Path(__file__).resolve().parent.parent
target = project / 'inputs/trustonic-efbdbfa3'
index = project / 'configs/trustonic-source-git-blobs.txt'
origin = ('https://raw.githubusercontent.com/oddhap/android_kernel_samsung_gta3xlwifi/'
          'efbdbfa3e216b0c300d381c340b0a22b24e15c13/drivers/gud/gud-exynos7885/')


def git_blob_id(contents):
    return sha1(f'blob {len(contents)}\0'.encode('ascii') + contents).hexdigest()


def fetch(line):
    expected, name = line.split()
    relative = PurePosixPath(name)
    if relative.is_absolute() or '..' in relative.parts:
        raise ValueError(f'Invalid source path: {name}')
    destination = target.joinpath(*relative.parts)
    if destination.exists():
        data = destination.read_bytes()
    else:
        with urlopen(origin + name, timeout=30) as response:
            data = response.read()
    if git_blob_id(data) != expected:
        raise ValueError(f'Git blob ID mismatch: {name}')
    if not destination.exists():
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes(data)


with ThreadPoolExecutor(max_workers=8) as pool:
    lines = index.read_text(encoding='utf-8-sig').splitlines()
    for _ in pool.map(fetch, lines):
        pass
print(f'Verified {len(lines)} Trustonic files')
