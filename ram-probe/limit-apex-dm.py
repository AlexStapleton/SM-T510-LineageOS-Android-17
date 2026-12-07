#!/usr/bin/env python3
"""Constrain the Boot diagnostic's device-mapper backing devices."""

from pathlib import Path


table = Path('drivers/md/dm-table.c')
source = table.read_text()
include = '#include <linux/blkdev.h>\n'
anchor = '''\tr = dm_devt_from_path(path, &dev);
\tif (r)
\t\treturn r;
'''
if source.count(include) != 1 or source.count(anchor) != 1:
    raise ValueError('Unexpected Linux 6.18 device table layout')

table.write_text(source.replace(include, include + '#include <linux/major.h>\n').replace(anchor, anchor + '''
\t/* Boot-only Android diagnostic: allow verified APEXes backed by loop. */
\tif (MAJOR(dev) != LOOP_MAJOR || strcmp(ti->type->name, "verity") ||
\t    (mode & BLK_OPEN_WRITE)) {
\t\tDMWARN_LIMIT("SMT510_APEX_PROBE: rejected %s backing %u:%u",
\t\t\t     ti->type->name, MAJOR(dev), MINOR(dev));
\t\treturn -EPERM;
\t}
'''))
