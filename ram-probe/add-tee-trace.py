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
trace_mali = '--trace-mali' in sys.argv[1:]
trace_display = '--trace-display' in sys.argv[1:]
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
if trace_mali:
    open_source = replace_once(
        open_source,
        '\tputname(tmp);\n\treturn fd;\n}',
        '''\tif (!strncmp(tmp->name, "/dev/mali", 9) || !strncmp(tmp->name, "/dev/dri/", 9))
\t\tpr_info_ratelimited("SMT510_MALI_PROBE: open comm=%s path=%s result=%d\\n",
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


def trace_ioctl(section, abi):
    if trace_display:
        section = replace_once(
            section,
            '\tif (fd_empty(f))\n\t\treturn -EBADF;',
            '\tif (fd_empty(f)) {\n'
            f'\t\tsmt510_display_ioctl(NULL, cmd, -EBADF, "{abi}");\n'
            '\t\treturn -EBADF;\n\t}',
        )
    section = section.replace('\t\treturn error;', '\t\tgoto trace;', 1)
    mali = '\n\tsmt510_mali_ioctl(fd_file(f), cmd, error);' if trace_mali else ''
    display = (
        f'\n\tsmt510_display_ioctl(fd_file(f), cmd, error, "{abi}");'
        if trace_display else ''
    )
    return section.replace(
        '\n\treturn error;\n}',
        '\ntrace:\n\tsmt510_tee_ioctl(fd_file(f), cmd, error);' + mali + display
        + '\n\treturn error;\n}',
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
    if trace_mali:
        output.write(r'''
static inline void smt510_mali_ioctl(const struct file *file, unsigned int cmd, int result)
{
	const char *name = file->f_path.dentry->d_name.name;

	if (S_ISCHR(file_inode(file)->i_mode) &&
	    (!strncmp(name, "mali", 4) || !strncmp(name, "renderD", 7)))
		pr_info_ratelimited("SMT510_MALI_PROBE: ioctl comm=%s device=%s cmd=%#x result=%d\n",
				    current->comm, name, cmd, result);
}
''')
    if trace_display:
        output.write(r'''
#include <linux/major.h>

/* Samsung's 32-bit Exynos composer passes this request to ioctl(). */
#define SMT510_WIN_CONFIG 0x441046d1

static inline void smt510_display_ioctl(const struct file *file, unsigned int cmd,
					int result, const char *abi)
{
	static atomic_t present_messages = ATOMIC_INIT(0);
	static atomic_t framebuffer_messages = ATOMIC_INIT(0);
	const struct inode *inode = file ? file_inode(file) : NULL;
	atomic_t *messages;

	if (cmd == SMT510_WIN_CONFIG)
		messages = &present_messages;
	else if (inode && S_ISCHR(inode->i_mode) && imajor(inode) == FB_MAJOR)
		messages = &framebuffer_messages;
	else
		return;

	if (atomic_read(messages) < 32 && atomic_inc_return(messages) <= 32)
		pr_info("SMT510_DISPLAY_IOCTL: abi=%s comm=%s node=%pd dev=%u:%u cmd=%#x result=%d\n",
			abi, current->comm, file ? file->f_path.dentry : NULL,
			inode ? imajor(inode) : 0, inode ? iminor(inode) : 0, cmd, result);
}
''')
open_path.write_text(open_source)
ioctl_path.write_text(
    ioctl_source[:native_start] + trace_ioctl(native, 'native') + trace_ioctl(compat, 'compat')
)
