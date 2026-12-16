// SPDX-License-Identifier: GPL-2.0
// Single-display diagnostic for the SM-T510's loader-owned simpledrm panel.
#define SMT510_LIVE_UI
#define SMT510_COMPOSER
#include "drm-pattern.c"
#include <hardware/gralloc.h>
#include <hardware/hwcomposer_defs.h>
#include <android/log.h>
#include <dlfcn.h>
#include <arm_neon.h>
#include <pthread.h>

#define REPORT(fmt, ...) do { \
    int saved_errno = errno; \
    fprintf(stderr, "T510DRM: " fmt "\n", ##__VA_ARGS__); \
    errno = saved_errno; \
    __android_log_print(ANDROID_LOG_WARN, "T510DRM", fmt, ##__VA_ARGS__); \
} while (0)
static const gralloc_module_t *mapper;
static __typeof__(((gralloc_module_t *)0)->lock) lock_buffer;
static __typeof__(((gralloc_module_t *)0)->unlock) unlock_buffer;
static int (*get_stride)(buffer_handle_t, int *);
#ifdef SMT510_CACHE_TEST
#include <sys/stat.h>
static int (*producer_usage)(buffer_handle_t, unsigned long long *);
static int (*consumer_usage)(buffer_handle_t, unsigned long long *);
#endif
static int card = -1;
static struct live_fb outputs[2];
static struct drm_mode_crtc panel;
static uint32_t connector;
static unsigned int submitted;
static unsigned int failures;
static pthread_mutex_t mode_lock = PTHREAD_MUTEX_INITIALIZER;
static int blanked;

#if defined(SMT510_ZERO_COPY) && !defined(SMT510_ATOMIC)
#error "SMT510_ZERO_COPY requires SMT510_ATOMIC"
#endif
#ifdef SMT510_ATOMIC
#include <sync/sync.h>
#include <linux/sync_file.h>
static uint32_t plane, fb_prop, fence_prop;
static int pending = -1;
#ifdef SMT510_PRIVATE_FENCE
// Keep the commit fence for scratch-buffer ownership only. SurfaceFlinger gets
// no present fence and the adapter keeps PresentFenceIsNotReliable, so the
// simpledrm completion time drives neither backpressure nor vsync prediction.
static const int private_fence = 1;
#else
static const int private_fence = 0;
static _Thread_local int present_fd = -1;

// postBuffer and presentDisplay run on the same HWC binder thread.
int t510_take_fence(void)
{
    int fd = present_fd;
    present_fd = -1;
    return fd;
}
#endif

static uint32_t property_id(uint32_t id, uint32_t type, const char *name)
{
    uint32_t ids[64];
    uint64_t values[64];
    struct drm_mode_obj_get_properties list = {
        .obj_type = type, .obj_id = id, .count_props = 64,
        .props_ptr = (uintptr_t)ids, .prop_values_ptr = (uintptr_t)values,
    };
    if (ioctl(card, DRM_IOCTL_MODE_OBJ_GETPROPERTIES, &list) || list.count_props > 64)
        return 0;
    for (unsigned i = 0; i < list.count_props; ++i) {
        struct drm_mode_get_property prop = { .prop_id = ids[i] };
        if (!ioctl(card, DRM_IOCTL_MODE_GETPROPERTY, &prop) && !strcmp(prop.name, name))
            return ids[i];
    }
    return 0;
}

static int init_atomic(void)
{
    struct drm_set_client_cap cap = { .capability = DRM_CLIENT_CAP_ATOMIC, .value = 1 };
    struct drm_mode_get_plane_res planes = { .plane_id_ptr = (uintptr_t)&plane, .count_planes = 1 };
    if (ioctl(card, DRM_IOCTL_SET_CLIENT_CAP, &cap) ||
        ioctl(card, DRM_IOCTL_MODE_GETPLANERESOURCES, &planes) || planes.count_planes != 1)
        return -1;
    fb_prop = property_id(plane, DRM_MODE_OBJECT_PLANE, "FB_ID");
    fence_prop = property_id(panel.crtc_id, DRM_MODE_OBJECT_CRTC, "OUT_FENCE_PTR");
#ifdef SMT510_ZERO_COPY
    const int zero_copy = 1;
#else
    const int zero_copy = 0;
#endif
    REPORT("atomic plane=%u fb_prop=%u fence_prop=%u private_fence=%d zero_copy=%d",
           plane, fb_prop, fence_prop, private_fence, zero_copy);
    if (!fb_prop || !fence_prop)
        return -1;
    // Establish mode and geometry once. First client frame targets buffer zero.
    panel.fb_id = outputs[1].fb.fb_id;
    return ioctl(card, DRM_IOCTL_MODE_SETCRTC, &panel);
}

static int retire_flip(void)
{
    if (pending < 0)
        return 0;
    if (sync_wait(pending, 1000)) {
        REPORT("fence wait failed errno=%d", errno);
        return -1;
    }
    if (submitted <= 3 || submitted % 600 == 0) {
        struct sync_file_info info = {0};
        int rc = ioctl(pending, SYNC_IOC_FILE_INFO, &info);
        REPORT("retired=%u info=%d status=%d fences=%u", submitted, rc, info.status, info.num_fences);
    }
    close(pending);
    pending = -1;
    return 0;
}

static int flip(uint32_t fb, int nonblock)
{
    int fd = -1;
    uint32_t objects[] = {plane, panel.crtc_id}, counts[] = {1, 1};
    uint32_t props[] = {fb_prop, fence_prop};
    uint64_t values[] = {fb, (uintptr_t)&fd};
    struct drm_mode_atomic req = {
        .flags = nonblock ? DRM_MODE_ATOMIC_NONBLOCK : 0, .count_objs = 2,
        .objs_ptr = (uintptr_t)objects, .count_props_ptr = (uintptr_t)counts,
        .props_ptr = (uintptr_t)props, .prop_values_ptr = (uintptr_t)values,
    };
    int rc = ioctl(card, DRM_IOCTL_MODE_ATOMIC, &req);
    if (rc && errno == EBUSY && nonblock) {
        req.flags = 0;
        rc = ioctl(card, DRM_IOCTL_MODE_ATOMIC, &req);
    }
    if (rc || fd < 0) {
        if (failures++ < 5)
            REPORT("atomic failed rc=%d fd=%d errno=%d", rc, fd, errno);
        return -EIO;
    }
    pending = fd;
#ifndef SMT510_PRIVATE_FENCE
    present_fd = fcntl(fd, F_DUPFD_CLOEXEC, 0);
    if (present_fd < 0) {
        REPORT("fence dup failed errno=%d", errno);
        return -EIO;
    }
#endif
    return 0;
}

#ifdef SMT510_ZERO_COPY
// Import the client target and let simpledrm's single copy to scanout swap red
// and blue (linux-6.18-t510-simpledrm-xbgr.patch). The commit is blocking: the
// adapter returns no release fence, so the kernel must finish reading the
// buffer before post returns it to SurfaceFlinger.
#define IMPORT_SLOTS 4
static struct { uint32_t handle, fb; uint64_t used; } imports[IMPORT_SLOTS];
static uint32_t shown_fb;
static uint64_t import_clock;

static void drop_import(unsigned i)
{
    struct drm_gem_close close_req = { .handle = imports[i].handle };
    if (imports[i].fb)
        ioctl(card, DRM_IOCTL_MODE_RMFB, &imports[i].fb);
    if (imports[i].handle)
        ioctl(card, DRM_IOCTL_GEM_CLOSE, &close_req);
    memset(&imports[i], 0, sizeof(imports[i]));
}

static uint32_t import_target(buffer_handle_t handle, int stride)
{
    if (handle->numFds < 1 || handle->data[0] < 0)
        return 0;
    struct drm_prime_handle prime = { .fd = handle->data[0] };
    if (ioctl(card, DRM_IOCTL_PRIME_FD_TO_HANDLE, &prime)) {
        if (failures++ < 4)
            REPORT("prime import failed errno=%d", errno);
        return 0;
    }
    unsigned victim = IMPORT_SLOTS;
    for (unsigned i = 0; i < IMPORT_SLOTS; ++i) {
        if (imports[i].handle == prime.handle) {
            imports[i].used = ++import_clock;
            return imports[i].fb;
        }
        // Never remove the framebuffer on screen: RMFB would disable the plane.
        if (imports[i].fb == shown_fb && shown_fb)
            continue;
        if (victim == IMPORT_SLOTS || imports[i].used < imports[victim].used)
            victim = i;
    }
    struct drm_mode_fb_cmd2 cmd = {
        .width = WIDTH, .height = HEIGHT, .pixel_format = DRM_FORMAT_XBGR8888,
        .handles = { prime.handle }, .pitches = { (uint32_t)stride * 4 },
    };
    if (ioctl(card, DRM_IOCTL_MODE_ADDFB2, &cmd)) {
        if (failures++ < 4)
            REPORT("XBGR8888 framebuffer failed errno=%d stride=%d", errno, stride);
        struct drm_gem_close close_req = { .handle = prime.handle };
        ioctl(card, DRM_IOCTL_GEM_CLOSE, &close_req);
        return 0;
    }
    drop_import(victim);
    imports[victim].handle = prime.handle;
    imports[victim].fb = cmd.fb_id;
    imports[victim].used = ++import_clock;
    REPORT("imported client target slot=%u handle=%u fb=%u stride=%d",
           victim, prime.handle, cmd.fb_id, stride);
    return cmd.fb_id;
}
#endif
#endif

// simpledrm has no panel power API. Keep the last client frame intact and
// flip to a black alternate buffer while Android has the display off.
int t510_power(int mode)
{
    if (mode != 0 && mode != 2)
        return -1;
    pthread_mutex_lock(&mode_lock);
    int rc = 0;
    if (blanked != (mode == 0)) {
#ifdef SMT510_ATOMIC
        if (retire_flip()) {
            pthread_mutex_unlock(&mode_lock);
            return -1;
        }
#endif
        struct live_fb *out = &outputs[(mode == 0 || !submitted ? submitted : submitted - 1) % 2];
        if (!mode)
            memset(out->pixels, 0, out->size);
        panel.fb_id = out->fb.fb_id;
        rc = ioctl(card, DRM_IOCTL_MODE_SETCRTC, &panel);
        if (!rc)
            blanked = !mode;
#ifdef SMT510_ZERO_COPY
        // Dumb buffers hold no client frame here: unblank shows black until
        // the next post.
        if (!rc)
            shown_fb = panel.fb_id;
#endif
        REPORT("power mode=%d black=%d rc=%d", mode, blanked, rc);
    }
    pthread_mutex_unlock(&mode_lock);
    return rc;
}

static uint64_t now_us(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (uint64_t)t.tv_sec * 1000000 + t.tv_nsec / 1000;
}

// Report bounded 30-frame means. Gap includes idle time and upstream work.
static void record_frame(uint64_t start, uint64_t locked, uint64_t converted,
                         uint64_t unlocked, uint64_t done)
{
    static uint64_t last, gap, lock, copy, release, commit, peak;
    if (last)
        gap += start - last;
    last = done;
    lock += locked - start;
    copy += converted - locked;
    release += unlocked - converted;
    commit += done - unlocked;
    if (done - start > peak)
        peak = done - start;
    if (submitted % 30)
        return;
    if (submitted <= 300 || (submitted <= 6000 && !(submitted % 300)))
        REPORT("frame=%u mean_us gap=%llu lock=%llu copy=%llu unlock=%llu commit=%llu max_post=%llu",
               submitted, (unsigned long long)(gap / (submitted == 30 ? 29 : 30)),
               (unsigned long long)(lock / 30), (unsigned long long)(copy / 30),
               (unsigned long long)(release / 30), (unsigned long long)(commit / 30),
               (unsigned long long)peak);
    gap = lock = copy = release = commit = peak = 0;
}

extern hw_device_t *create_adapter(framebuffer_device_t *fb);

static int shutdown_display(hw_device_t *device)
{
    (void)device;
#ifdef SMT510_ATOMIC
    if (pending >= 0)
        close(pending);
    pending = -1;
#ifdef SMT510_ZERO_COPY
    if (card >= 0)
        for (unsigned i = 0; i < IMPORT_SLOTS; ++i)
            drop_import(i);
    shown_fb = 0;
#endif
#endif
    for (unsigned i = 0; i < 2; ++i) {
        if (outputs[i].pixels && outputs[i].pixels != MAP_FAILED)
            munmap(outputs[i].pixels, outputs[i].size);
    }
    memset(outputs, 0, sizeof(outputs));
    if (card >= 0)
        close(card);
    card = -1;
    return 0;
}

static int post_locked(framebuffer_device_t *fb, buffer_handle_t handle)
{
    (void)fb;
    uint64_t start = now_us();
#ifdef SMT510_ATOMIC
    // The previous commit must release the older of the two scratch buffers.
    if (retire_flip())
        return -EIO;
#endif
    int stride = 0;
    if (get_stride(handle, &stride) || stride < WIDTH || stride > 2048) {
        if (failures++ < 4)
            REPORT("unsupported gralloc stride=%d", stride);
        return -EINVAL;
    }
#ifdef SMT510_ZERO_COPY
    uint32_t imported = import_target(handle, stride);
    if (!imported)
        return -EIO;
    uint64_t looked_up = now_us();
    if (flip(imported, 0))
        return -EIO;
    shown_fb = imported;
    ++submitted;
    // lock = import and lookup; commit includes the kernel's copy to scanout.
    record_frame(start, looked_up, looked_up, looked_up, now_us());
    if (submitted == 1 || submitted == 30 || submitted == 300 || submitted == 1000)
        REPORT("presented %u imported client targets at %ux%u", submitted, WIDTH, HEIGHT);
    return 0;
#else
    struct live_fb *out = &outputs[submitted % 2];
    void *source = NULL;
#ifdef SMT510_CACHE_TEST
    if (submitted < 6 && handle->numFds > 0) {
        struct stat64 st = {0};
        unsigned long long p = 0, c = 0;
        int ok = fstat64(handle->data[0], &st);
        int pr = producer_usage ? producer_usage(handle, &p) : -1;
        int cr = consumer_usage ? consumer_usage(handle, &c) : -1;
        REPORT("client ino=%llu stat=%d stride=%d producer=%#llx(%d) consumer=%#llx(%d)",
               (unsigned long long)st.st_ino, ok, stride, p, pr, c, cr);
    }
#endif
    int result = lock_buffer(mapper, handle, GRALLOC_USAGE_SW_READ_OFTEN,
                              0, 0, WIDTH, HEIGHT, &source);
    if (result || !source) {
        if (failures++ < 4)
            REPORT("gralloc lock failed rc=%d fds=%d ints=%d", result, handle->numFds, handle->numInts);
        if (!result)
            unlock_buffer(mapper, handle);
        return -EIO;
    }
    uint64_t locked = now_us();
#ifdef SMT510_COPY_COMPARE
    // Alternate direct and staged conversion in 30-frame windows, then
    // return to the baseline. Neither source nor destination is remapped.
    static uint32_t scratch[16][WIDTH] __attribute__((aligned(64)));
    static uint64_t read_us, convert_us, write_us;
    int staged = submitted < 300 && (submitted / 30) % 2;
    if (staged) {
        _Static_assert(HEIGHT % 16 == 0 && WIDTH % 16 == 0, "whole tiles");
        for (unsigned y = 0; y < HEIGHT; y += 16) {
            uint64_t a = now_us();
            for (unsigned n = 0; n < 16; ++n)
                memcpy(scratch[n], (uint32_t *)source + (y + n) * stride, WIDTH * 4);
            uint64_t b = now_us();
            for (unsigned n = 0; n < 16; ++n)
                for (unsigned x = 0; x < WIDTH; x += 16) {
                    uint8_t *p = (uint8_t *)&scratch[n][x];
                    uint8x16x4_t v = vld4q_u8(p);
                    uint8x16_t r = v.val[0];
                    v.val[0] = v.val[2];
                    v.val[2] = r;
                    vst4q_u8(p, v);
                }
            uint64_t c = now_us();
            for (unsigned n = 0; n < 16; ++n)
                memcpy((char *)out->pixels + (y + n) * out->fb.pitches[0],
                       scratch[n], WIDTH * 4);
            read_us += b - a;
            convert_us += c - b;
            write_us += now_us() - c;
        }
    } else
#endif
    // The adapter advertises a single RGBA8888 target. simpledrm uses XRGB8888.
    for (unsigned y = 0; y < HEIGHT; ++y) {
        const uint32_t *in = (const uint32_t *)source + y * stride;
        uint32_t *row = (uint32_t *)((char *)out->pixels + y * out->fb.pitches[0]);
        _Static_assert(WIDTH % 16 == 0, "whole NEON blocks required");
        for (unsigned x = 0; x < WIDTH; x += 16) {
            uint8x16x4_t rgba = vld4q_u8((const uint8_t *)(in + x));
            uint8x16_t red = rgba.val[0];
            rgba.val[0] = rgba.val[2];
            rgba.val[2] = red;
            vst4q_u8((uint8_t *)(row + x), rgba);
        }
    }
    uint64_t converted = now_us();
    result = unlock_buffer(mapper, handle);
    if (result)
        return result;
    uint64_t unlocked = now_us();
    panel.fb_id = out->fb.fb_id;
#ifdef SMT510_ATOMIC
    if (flip(panel.fb_id, 1))
        return -EIO;
#else
    if (ioctl(card, DRM_IOCTL_MODE_SETCRTC, &panel)) {
        if (failures++ < 4)
            REPORT("SETCRTC failed errno=%d", errno);
        return -EIO;
    }
#endif
    ++submitted;
#ifdef SMT510_COPY_COMPARE
    if (staged && submitted % 30 == 0) {
        REPORT("staged frame=%u mean_us read=%llu swizzle=%llu write=%llu",
               submitted, (unsigned long long)(read_us / 30),
               (unsigned long long)(convert_us / 30), (unsigned long long)(write_us / 30));
        read_us = convert_us = write_us = 0;
    }
#endif
    record_frame(start, locked, converted, unlocked, now_us());
    if (submitted == 1 || submitted == 30 || submitted == 300 || submitted == 1000)
        REPORT("presented %u client targets at %ux%u", submitted, WIDTH, HEIGHT);
    return 0;
#endif
}

static int post(framebuffer_device_t *fb, buffer_handle_t handle)
{
    pthread_mutex_lock(&mode_lock);
    int rc = blanked ? 0 : post_locked(fb, handle);
    pthread_mutex_unlock(&mode_lock);
    return rc;
}

static framebuffer_device_t framebuffer = {
    .common = { .tag = HARDWARE_DEVICE_TAG, .close = shutdown_display },
    .width = WIDTH, .height = HEIGHT, .stride = WIDTH,
    .format = HAL_PIXEL_FORMAT_RGBA_8888,
    .xdpi = 224, .ydpi = 224, .fps = 60,
    .minSwapInterval = 1, .maxSwapInterval = 1, .numFramebuffers = 2,
    .post = post,
};

static int open_composer(const hw_module_t *module, const char *name, hw_device_t **device)
{
    REPORT("open %s", name);
    if (strcmp(name, HWC_HARDWARE_COMPOSER) || card >= 0)
        return -EINVAL;
    // Samsung exports the gralloc0 wrappers independently of the module table.
    static void *lib;
    if (!lib)
        lib = dlopen("/vendor/lib/hw/gralloc.exynos7904.so", RTLD_NOW | RTLD_LOCAL);
    if (!lib) {
        REPORT("gralloc dlopen failed: %s", dlerror());
        return -ENODEV;
    }
    mapper = dlsym(lib, "HMI");
#ifdef SMT510_CACHE_TEST
    producer_usage = dlsym(lib, "_Z40mali_gralloc_get_producer_usage_internalPK13native_handlePy");
    consumer_usage = dlsym(lib, "_Z40mali_gralloc_get_consumer_usage_internalPK13native_handlePy");
#endif
    get_stride = dlsym(lib, "_Z28mali_gralloc_query_getstridePK13native_handlePi");
    lock_buffer = dlsym(lib, "_Z12gralloc_lockPK16gralloc_module_tPK13native_handleiiiiiPPv");
    unlock_buffer = dlsym(lib, "_Z14gralloc_unlockPK16gralloc_module_tPK13native_handle");
    if (!mapper || !get_stride || !lock_buffer || !unlock_buffer) {
        REPORT("gralloc symbols module=%d stride=%d lock=%d unlock=%d",
               !!mapper, !!get_stride, !!lock_buffer, !!unlock_buffer);
        return -ENOSYS;
    }
    REPORT("resolved Samsung gralloc exports");
    card = open("/dev/dri/card0", O_RDWR | O_CLOEXEC);
    if (card < 0 || find_panel(card, &panel, &connector) ||
        create_live_fb(card, &outputs[0]) || create_live_fb(card, &outputs[1])) {
        REPORT("DRM initialization failed fd=%d errno=%d", card, errno);
        shutdown_display(NULL);
        return -ENODEV;
    }
#ifdef SMT510_ATOMIC
    if (init_atomic()) {
        REPORT("atomic initialization failed errno=%d", errno);
        shutdown_display(NULL);
        return -ENODEV;
    }
#endif
    *device = create_adapter(&framebuffer);
    (*device)->tag = HARDWARE_DEVICE_TAG;
    (*device)->version = HWC_DEVICE_API_VERSION_2_0;
    (*device)->module = (hw_module_t *)module;
    REPORT("HWC2 simpledrm initialized");
    return 0;
}

static hw_module_methods_t methods = { .open = open_composer };
__attribute__((visibility("default"))) hw_module_t HAL_MODULE_INFO_SYM = {
    .tag = HARDWARE_MODULE_TAG, .module_api_version = HARDWARE_MODULE_API_VERSION(0, 1),
    .hal_api_version = HARDWARE_HAL_API_VERSION, .id = HWC_HARDWARE_MODULE_ID,
    .name = "SM-T510 guarded simpledrm", .author = "SM-T510 project", .methods = &methods,
};
