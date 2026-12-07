#!/usr/bin/env python3
"""Add diagnostic-only logging to the pinned Linux 6.18 syscall paths."""

from pathlib import Path
import sys


def replace_once(source, old, new):
    if source.count(old) != 1:
        raise ValueError(f"Unexpected kernel source around {old.splitlines()[0]!r}")
    return source.replace(old, new, 1)


include = '#include "internal.h"\n'
trace_include = include + '#include "smt510-tee-trace.h"\n'
open_path = Path('fs/open.c')
ioctl_path = Path('fs/ioctl.c')
open_source = replace_once(open_path.read_text(), include, trace_include)
open_source = replace_once(
    open_source,
    '\tputname(tmp);\n\treturn fd;\n}',
    '''\tif ((tmp->name[0] != '/' || !strncmp(tmp->name, "/dev/", 5)) &&
\t    smt510_tee_name(tmp->name))
\t\tpr_info_ratelimited("SMT510_TEE_TRACE: open comm=%s path=%s result=%d\\n",
\t\t\t\t    current->comm, tmp->name, fd);
\tputname(tmp);
\treturn fd;
}''',
)
if '--trace-netd' in sys.argv[1:]:
    open_source = replace_once(
        open_source,
        '\tputname(tmp);\n\treturn fd;\n}',
        '''\tif (fd < 0 && (!strcmp(current->comm, "netd") ||
\t\t       !strcmp(current->comm, "netd1shot")) &&
\t    (!strncmp(tmp->name, "/proc/net/", 10) ||
\t     !strncmp(tmp->name, "/sys/fs/bpf/", 12) ||
\t     !strncmp(tmp->name, "/dev/", 5)))
\t\tpr_info_ratelimited("SMT510_NETD_PROBE: open comm=%s path=%s result=%d\\n",
\t\t\t\t    current->comm, tmp->name, fd);
\tputname(tmp);
\treturn fd;
}''',
    )

ioctl_source = ioctl_path.read_text()
if include in ioctl_source:
    ioctl_source = replace_once(ioctl_source, include, trace_include)
else:
    ioctl_source = replace_once(
        ioctl_source, 'SYSCALL_DEFINE3(ioctl,',
        '#include "smt510-tee-trace.h"\n\nSYSCALL_DEFINE3(ioctl,',
    )
native_start = ioctl_source.index('SYSCALL_DEFINE3(ioctl,')
compat_start = ioctl_source.index('COMPAT_SYSCALL_DEFINE3(ioctl,')
native = ioctl_source[native_start:compat_start]
compat = ioctl_source[compat_start:]
for section in (native, compat):
    if section.count('\t\treturn error;') != 1 or section.count('\n\treturn error;\n}') != 1:
        raise ValueError('Unexpected native or compat ioctl exits')


def trace_ioctl(section):
    section = section.replace('\t\treturn error;', '\t\tgoto trace;', 1)
    return section.replace(
        '\n\treturn error;\n}',
        '\ntrace:\n\tsmt510_tee_ioctl(fd_file(f), cmd, error);\n\treturn error;\n}',
        1,
    )


header = Path('fs/smt510-tee-trace.h')
with header.open('x') as output:
    output.write(r'''/* Diagnostic logging for the SM-T510 vendor TEE interfaces. */
#include <linux/ratelimit.h>
#include <linux/sched.h>
#include <linux/string.h>

static inline bool smt510_tee_name(const char *path)
{
	const char *name = strrchr(path, '/');

	name = name ? name + 1 : path;
	return !strncmp(name, "mobicore", 8) || !strncmp(name, "tee", 3) ||
	       !strncmp(name, "tzdev", 5) || !strncmp(name, "t-base", 6) ||
	       !strncmp(name, "mc_user", 7) || !strncmp(name, "mc_admin", 8);
}

static inline void smt510_tee_ioctl(const struct file *file, unsigned int cmd, int result)
{
	const char *name = file->f_path.dentry->d_name.name;

	if (S_ISCHR(file_inode(file)->i_mode) && smt510_tee_name(name))
		pr_info_ratelimited("SMT510_TEE_TRACE: ioctl comm=%s device=%s cmd=%#x result=%d\n",
				    current->comm, name, cmd, result);
}
''')
open_path.write_text(open_source)
ioctl_path.write_text(ioctl_source[:native_start] + trace_ioctl(native) + trace_ioctl(compat))
