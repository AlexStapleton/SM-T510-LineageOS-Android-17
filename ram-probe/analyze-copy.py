"""Analyze 300 diagnostic submissions, ignoring duplicate logcat relay lines."""
import csv
import re
import sys
from pathlib import Path

rows = {}
for line in Path(sys.argv[1]).read_text(errors="replace").splitlines():
    match = re.search(r"composer@\S+ T510DRM: (staged )?frame=(\d+) mean_us (.*)", line)
    if not match:
        continue
    frame = int(match[2])
    if frame > 300:
        continue
    values = dict(re.findall(r"(\w+)=(\d+)", match[3]))
    row = rows.setdefault(frame, {})
    if row.keys() & values.keys():
        raise SystemExit("Duplicate window, check for HAL restart")
    row.update({k: int(v) for k, v in values.items()})

if sorted(rows) != list(range(30, 301, 30)):
    raise SystemExit(f"Incomplete run: {sorted(rows)}")
writer = csv.writer(sys.stdout)
keys = "gap lock copy unlock commit max_post read swizzle write".split()
writer.writerow(["end_frame", "method"] + [key + "_us" for key in keys])
for frame, row in sorted(rows.items()):
    staged = frame % 60 == 0
    required = keys if staged else keys[:6]
    if set(row) != set(required):
        raise SystemExit(f"Missing or unexpected values at {frame}")
    writer.writerow([frame, "staged" if staged else "direct"] + [row.get(k) for k in keys])
