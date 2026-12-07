#!/usr/bin/env python3
"""Adapt the pinned Exynos Trustonic driver to the Linux 6.18 build interfaces."""

from pathlib import Path
import sys


driver = Path(sys.argv[1])


def change(file, before, after):
    path = driver / file
    source = path.read_text()
    if source.count(before) != 1:
        raise ValueError(f"Unexpected source in {file} around {before.splitlines()[0]!r}")
    path.write_text(source.replace(before, after, 1))


change('Makefile', '-I$(GUD_ROOT_FOLDER)/MobiCoreDriver', '-I$(src)')
change('main.c', '#define MC_DEVICE_PROPNAME', '#include <linux/of.h>\n\n#define MC_DEVICE_PROPNAME')
change('main.c', 'class_create(THIS_MODULE, "trustonic_tee")', 'class_create("trustonic_tee")')
change('client.c', 'vmarea->vm_flags |= VM_IO;', 'vm_flags_set(vmarea, VM_IO);')
change('client.c', 'order > MAX_ORDER', 'order > MAX_PAGE_ORDER')
change('user.c', '''\tif (_IOC_DIR(cmd) & _IOC_READ)
\t\terr = !access_ok(VERIFY_WRITE, uarg, _IOC_SIZE(cmd));
\telse if (_IOC_DIR(cmd) & _IOC_WRITE)
\t\terr = !access_ok(VERIFY_READ, uarg, _IOC_SIZE(cmd));''', '''\tif (_IOC_DIR(cmd) & (_IOC_READ | _IOC_WRITE))
\t\terr = !access_ok(uarg, _IOC_SIZE(cmd));''')

change('fastcall.c', 'static DEFINE_KTHREAD_WORKER(fastcall_worker);', '''static struct kthread_worker fastcall_worker;
#ifdef TBASE_CORE_SWITCHER
static int tee_cpuhp_state;
#endif''')
change('fastcall.c', '\tfastcall_thread = kthread_create(', '\tkthread_init_worker(&fastcall_worker);\n\tfastcall_thread = kthread_create(')
change('fastcall.c', '\t\tmc_dev_err("cannot create fastcall wq: %d", ret);', '\t\tmc_dev_err("cannot create fastcall wq: %d", ret);\n\t\tmc_clock_exit();')
change('fastcall.c', '''\t\tmc_dev_err("cpu online callback setup failed: %d", ret);
\t\treturn ret;
\t}
''', '''\t\tmc_dev_err("cpu online callback setup failed: %d", ret);
\t\tkthread_stop(fastcall_thread);
\t\tfastcall_thread = NULL;
\t\tmc_clock_exit();
\t\treturn ret;
\t}
\ttee_cpuhp_state = ret;
''')
change('fastcall.c', 'cpuhp_remove_state_nocalls(CPUHP_AP_ONLINE_DYN);', 'cpuhp_remove_state_nocalls(tee_cpuhp_state);')
change('mcp.c', 'system_freezing_cnt.counter == 1', 'freezing(current)')
change('nq.c', '#include <linux/irq.h>', '#include <linux/irq.h>\n#include <linux/timekeeping.h>')
change('nq.c', 'struct timespec tm;', 'struct timespec64 tm;')
change('nq.c', 'getnstimeofday(&tm);', 'ktime_get_real_ts64(&tm);')
change('nq.c', 'getrawmonotonic(&tm);', 'ktime_get_raw_ts64(&tm);')
change('session.c', '\t\tdesc->flags = CRYPTO_TFM_REQ_MAY_SLEEP;\n', '')

mmu_file = driver / 'mmu.c'
mmu = mmu_file.read_text()
start = mmu.index('#if KERNEL_VERSION(4, 6, 0) > LINUX_VERSION_CODE\nstatic inline long gup_local')
end = mmu.index('static inline long gup_local_repeat', start)
mmu_file.write_text(mmu[:start] + '''static inline long gup_local(struct mm_struct *mm, uintptr_t start,
\t\t\t     unsigned long nr_pages, int write,
\t\t\t     struct page **pages)
{
\tunsigned int flags = FOLL_LONGTERM;

\tif (write)
\t\tflags |= FOLL_WRITE;

\treturn pin_user_pages_remote(mm, start, nr_pages, flags, pages, NULL);
}

''' + mmu[end:])
change('mmu.c', '\tbool\t\tuser;\t\t/* Pages are from user space */', '\tbool\t\tuser;\t\t/* Pages are from user space */\n\tbool\t\twrite;\t\t/* Secure world may modify the buffer */')
change('mmu.c', '\t\t\t\tput_page(pte_page(pte));', '''\t\t\t\tstruct page *page = pte_page(pte);

\t\t\t\tunpin_user_pages_dirty_lock(&page, 1, mmu->write);''')
change('mmu.c', 'down_read(&mm->mmap_sem);', 'mmap_read_lock(mm);')
change('mmu.c', 'up_read(&mm->mmap_sem);', 'mmap_read_unlock(mm);')
change('mmu.c', 'release_pages(pages, gup_ret, 0);', 'unpin_user_pages(pages, gup_ret);')
change('mmu.c', '\t\t\tmmu->user = true;', '\t\t\tmmu->user = true;\n\t\t\tmmu->write = write;')
change('mmu.c', 'dma_buf_map_attachment(mmu->attach,', 'dma_buf_map_attachment_unlocked(mmu->attach,')
change('mmu.c', 'dma_buf_unmap_attachment(mmu->attach,', 'dma_buf_unmap_attachment_unlocked(mmu->attach,')

change('main.c', 'static int mobicore_probe(struct platform_device *pdev)', '''/* The diagnostic starts the real probe after the USB console is ready. */
static bool probe_enabled;
module_param_named(probe_enabled, probe_enabled, bool, 0600);

static int mobicore_probe(struct platform_device *pdev)''')
change('main.c', '\tif (pdev)\n\t\tg_ctx.mcd->of_node', '\tif (!probe_enabled)\n\t\treturn -ENODEV;\n\n\tif (pdev)\n\t\tg_ctx.mcd->of_node')
change('main.c', 'MODULE_LICENSE("GPL v2");', 'MODULE_LICENSE("GPL v2");\nMODULE_IMPORT_NS("DMA_BUF");')
