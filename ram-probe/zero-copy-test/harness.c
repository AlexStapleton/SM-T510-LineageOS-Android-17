// SPDX-License-Identifier: GPL-2.0
// QEMU test for the composer's post path. Runs as /init on an arm64 kernel
// with a T510-shaped simple-framebuffer. Client targets come from the system
// DMA-BUF heap, are posted through the real drm-composer.c, and every scanout
// pixel is checked through /dev/mem.
#include "../drm-composer.c"
#include <linux/dma-buf.h>
#include <linux/dma-heap.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <sys/reboot.h>
#include <sys/syscall.h>

#ifndef SCANOUT_BASE
#error "Pass -DSCANOUT_BASE=<simple-framebuffer address>"
#endif
#define STRIDE 1216 // pixels, wider than WIDTH like a padded gralloc buffer
#define TARGETS 5
#define SCANOUT_PITCH 4800

static struct { native_handle_t h; int fd; } targets[TARGETS];
static void *maps[TARGETS];

hw_device_t *create_adapter(framebuffer_device_t *fb)
{
    (void)fb;
    return NULL;
}

static int stub_stride(buffer_handle_t handle, int *stride)
{
    (void)handle;
    *stride = STRIDE;
    return 0;
}

static int stub_lock(const gralloc_module_t *module, buffer_handle_t handle, int usage,
                     int l, int t, int w, int h, void **vaddr)
{
    (void)module; (void)usage; (void)l; (void)t; (void)w; (void)h;
    for (int i = 0; i < TARGETS; ++i)
        if (handle == &targets[i].h) {
            struct dma_buf_sync sync = { DMA_BUF_SYNC_START | DMA_BUF_SYNC_READ };
            ioctl(targets[i].fd, DMA_BUF_IOCTL_SYNC, &sync);
            *vaddr = maps[i];
            return 0;
        }
    return -1;
}

static int stub_unlock(const gralloc_module_t *module, buffer_handle_t handle)
{
    (void)module;
    for (int i = 0; i < TARGETS; ++i)
        if (handle == &targets[i].h) {
            struct dma_buf_sync sync = { DMA_BUF_SYNC_END | DMA_BUF_SYNC_READ };
            return ioctl(targets[i].fd, DMA_BUF_IOCTL_SYNC, &sync);
        }
    return -1;
}

// Android RGBA_8888 bytes in memory: R, G, B, A.
static uint32_t rgba(unsigned k, unsigned x, unsigned y)
{
    uint8_t r = x + 37 * k, g = y + 11 * k, b = (x ^ y) + 101 * k;
    return 0x55000000u | (uint32_t)b << 16 | (uint32_t)g << 8 | r;
}

// Expected XRGB8888 scanout pixel, ignoring the X byte.
static uint32_t xrgb(unsigned k, unsigned x, unsigned y)
{
    uint32_t p = rgba(k, x, y);
    return (p & 0xff) << 16 | (p & 0xff00) | (p >> 16 & 0xff);
}

static int check_scanout(const volatile uint32_t *scanout, int k, const char *step)
{
    unsigned bad = 0, first_x = 0, first_y = 0;
    uint32_t got = 0, want = 0;
    for (unsigned y = 0; y < HEIGHT; ++y)
        for (unsigned x = 0; x < WIDTH; ++x) {
            uint32_t p = scanout[y * (SCANOUT_PITCH / 4) + x] & 0xffffff;
            uint32_t e = k < 0 ? 0 : xrgb(k, x, y);
            if (p != e && !bad++) {
                first_x = x; first_y = y; got = p; want = e;
            }
        }
    if (bad)
        printf("TEST FAIL %s: %u pixels differ, first at %u,%u got %06x want %06x\n",
               step, bad, first_x, first_y, got, want);
    else
        printf("TEST ok %s\n", step);
    return bad ? -1 : 0;
}

static void finish(int rc)
{
    printf("ZERO_COPY_TEST %s\n", rc ? "FAIL" : "PASS");
    fflush(stdout);
    sync();
    reboot(RB_POWER_OFF);
    _exit(rc);
}

int main(void)
{
    mkdir("/dev", 0755);
    mount("devtmpfs", "/dev", "devtmpfs", 0, NULL);
    // The initramfs has no /dev/console, so attach stdio now.
    int console = open("/dev/console", O_RDWR);
    if (console >= 0) {
        dup2(console, 1);
        dup2(console, 2);
    }
#ifdef SMT510_ZERO_COPY
    puts("TEST mode zero-copy");
#else
    puts("TEST mode userspace copy");
#endif
    static gralloc_module_t module = { .lock = stub_lock, .unlock = stub_unlock };
    mapper = &module;
    lock_buffer = stub_lock;
    unlock_buffer = stub_unlock;
    get_stride = stub_stride;

    card = open("/dev/dri/card0", O_RDWR | O_CLOEXEC);
    if (card < 0 || find_panel(card, &panel, &connector) ||
        create_live_fb(card, &outputs[0]) || create_live_fb(card, &outputs[1]) || init_atomic()) {
        printf("TEST FAIL DRM setup errno=%d\n", errno);
        finish(1);
    }

    uint32_t formats[8];
    struct drm_mode_get_plane info = { .plane_id = plane, .format_type_ptr = (uintptr_t)formats,
                                       .count_format_types = 8 };
    int xbgr = 0;
    if (!ioctl(card, DRM_IOCTL_MODE_GETPLANE, &info))
        for (unsigned i = 0; i < info.count_format_types && i < 8; ++i)
            xbgr |= formats[i] == DRM_FORMAT_XBGR8888;
    printf("TEST plane formats=%u xbgr8888=%d\n", info.count_format_types, xbgr);

    int heap = open("/dev/dma_heap/system", O_RDWR | O_CLOEXEC);
    size_t size = (size_t)STRIDE * 4 * HEIGHT;
    for (int k = 0; k < TARGETS; ++k) {
        struct dma_heap_allocation_data alloc = { .len = size, .fd_flags = O_RDWR | O_CLOEXEC };
        if (heap < 0 || ioctl(heap, DMA_HEAP_IOCTL_ALLOC, &alloc)) {
            printf("TEST FAIL heap allocation errno=%d\n", errno);
            finish(1);
        }
        targets[k].fd = alloc.fd;
        targets[k].h.numFds = 1;
        targets[k].h.data[0] = alloc.fd;
        maps[k] = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, alloc.fd, 0);
        struct dma_buf_sync sync = { DMA_BUF_SYNC_START | DMA_BUF_SYNC_WRITE };
        ioctl(alloc.fd, DMA_BUF_IOCTL_SYNC, &sync);
        for (unsigned y = 0; y < HEIGHT; ++y)
            for (unsigned x = 0; x < STRIDE; ++x)
                ((uint32_t *)maps[k])[y * STRIDE + x] = x < WIDTH ? rgba(k, x, y) : 0xdeadbeef;
        sync.flags = DMA_BUF_SYNC_END | DMA_BUF_SYNC_WRITE;
        ioctl(alloc.fd, DMA_BUF_IOCTL_SYNC, &sync);
    }

    int mem = open("/dev/mem", O_RDWR | O_SYNC);
    volatile uint32_t *scanout = mmap(NULL, SCANOUT_PITCH * HEIGHT, PROT_READ, MAP_SHARED,
                                      mem, SCANOUT_BASE);
    if (mem < 0 || scanout == MAP_FAILED) {
        printf("TEST FAIL scanout map errno=%d\n", errno);
        finish(1);
    }

    // Reuse, then more targets than cache slots, then an evicted target again.
    static const int order[] = { 0, 1, 2, 0, 1, 2, 3, 4, 0, 4 };
    int rc = 0;
    uint64_t total = 0;
    for (unsigned n = 0; n < sizeof(order) / sizeof(order[0]); ++n) {
        char step[48];
        snprintf(step, sizeof(step), "post %u target %d", n, order[n]);
        uint64_t t0 = now_us();
        if (post(&framebuffer, &targets[order[n]].h)) {
            printf("TEST FAIL %s: post returned error\n", step);
            finish(1);
        }
        total += now_us() - t0;
#ifndef SMT510_PRIVATE_FENCE
        int fence = t510_take_fence();
        struct sync_file_info fi = { 0 };
        if (fence < 0 || ioctl(fence, SYNC_IOC_FILE_INFO, &fi)) {
            printf("TEST FAIL %s: no present fence\n", step);
            rc = -1;
        }
#ifdef SMT510_ZERO_COPY
        // The commit was blocking, so the fence must already have signaled.
        else if (fi.status != 1) {
            printf("TEST FAIL %s: fence status %d after blocking commit\n", step, fi.status);
            rc = -1;
        }
#endif
        if (fence >= 0)
            close(fence);
#endif
#ifndef SMT510_ZERO_COPY
        retire_flip(); // the userspace copy commit is nonblocking
#endif
        rc |= check_scanout(scanout, order[n], step);
    }
#ifdef SMT510_ZERO_COPY
    unsigned used = 0;
    for (unsigned i = 0; i < IMPORT_SLOTS; ++i)
        used += imports[i].fb != 0;
    int shown = 0;
    for (unsigned i = 0; i < IMPORT_SLOTS; ++i)
        shown |= imports[i].fb == shown_fb;
    printf("TEST cache slots used=%u shown_fb_cached=%d\n", used, shown);
    if (used != IMPORT_SLOTS || !shown)
        rc = -1;
#endif
    printf("TEST mean post %llu us over %zu posts (QEMU TCG, not a hardware timing)\n",
           (unsigned long long)(total / (sizeof(order) / sizeof(order[0]))),
           sizeof(order) / sizeof(order[0]));

    rc |= t510_power(0) ? -1 : 0;
    rc |= check_scanout(scanout, -1, "blank shows black");
    rc |= t510_power(2) ? -1 : 0;
    if (post(&framebuffer, &targets[3].h))
        rc = -1;
#ifndef SMT510_PRIVATE_FENCE
    int fence = t510_take_fence();
    if (fence >= 0)
        close(fence);
#endif
#ifndef SMT510_ZERO_COPY
    retire_flip();
#endif
    rc |= check_scanout(scanout, 3, "post after unblank");
    shutdown_display(NULL);
    finish(rc);
}
