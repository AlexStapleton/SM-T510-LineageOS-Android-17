// SPDX-License-Identifier: GPL-2.0
// Minimal stand-ins for the Android HAL types drm-composer.c uses, so the
// composer can be linked into a Linux test harness. Not ABI compatible.
#pragma once
#include <stdint.h>

typedef struct native_handle {
    int version, numFds, numInts;
    int data[];
} native_handle_t;
typedef const native_handle_t *buffer_handle_t;

struct hw_module_t;
typedef struct hw_device_t {
    uint32_t tag, version;
    struct hw_module_t *module;
    int (*close)(struct hw_device_t *device);
} hw_device_t;
typedef struct hw_module_methods_t {
    int (*open)(const struct hw_module_t *module, const char *id, struct hw_device_t **device);
} hw_module_methods_t;
typedef struct hw_module_t {
    uint32_t tag;
    uint16_t module_api_version, hal_api_version;
    const char *id, *name, *author;
    hw_module_methods_t *methods;
} hw_module_t;

typedef struct gralloc_module_t {
    hw_module_t common;
    int (*lock)(const struct gralloc_module_t *module, buffer_handle_t handle, int usage,
                int l, int t, int w, int h, void **vaddr);
    int (*unlock)(const struct gralloc_module_t *module, buffer_handle_t handle);
} gralloc_module_t;

typedef struct framebuffer_device_t {
    hw_device_t common;
    uint32_t flags, width, height;
    int stride, format;
    float xdpi, ydpi, fps;
    int minSwapInterval, maxSwapInterval, numFramebuffers;
    int (*post)(struct framebuffer_device_t *dev, buffer_handle_t buffer);
} framebuffer_device_t;

#define HARDWARE_MODULE_TAG 0x48574d54
#define HARDWARE_DEVICE_TAG 0x48574454
#define HARDWARE_MODULE_API_VERSION(maj, min) ((((maj) & 0xff) << 8) | ((min) & 0xff))
#define HARDWARE_HAL_API_VERSION HARDWARE_MODULE_API_VERSION(1, 0)
#define GRALLOC_USAGE_SW_READ_OFTEN 0x3
#define HAL_PIXEL_FORMAT_RGBA_8888 1
