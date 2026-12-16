#include <stdlib.h>
#include <string.h>
#include <hardware/gralloc.h>
namespace android {
static uint64_t t510Usage(const std::string& name, uint32_t width, uint32_t height,
                          PixelFormat format, uint32_t layers, uint64_t usage) {
    if (width != 1200 || height != 1920 || layers != 1 ||
        (usage & GRALLOC_USAGE_PROTECTED) || !(usage & GRALLOC_USAGE_HW_FB) ||
        strcmp(getprogname(), "surfaceflinger") != 0)
        return usage;
    // Exactly the three client targets correlated by DMA-BUF inode. Exclude
    // preallocated 0x1a00 buffers and any usage with extra flags.
    constexpr uint64_t required = GRALLOC_USAGE_HW_COMPOSER | GRALLOC_USAGE_HW_RENDER |
                                  GRALLOC_USAGE_HW_FB | GRALLOC_USAGE_HW_TEXTURE;
    static_assert(required == 0x1b00);
    const bool target = usage == required && format == PIXEL_FORMAT_RGBA_8888;
    const uint64_t selected = target ? usage | GRALLOC_USAGE_SW_READ_OFTEN : usage;
    if (!(usage & GRALLOC_USAGE_SW_READ_MASK))
        ALOGW("T510CACHE framebuffer target=%d format=%d usage=%" PRIx64 " selected=%" PRIx64
              " name=%.48s", target, format, usage, selected, name.c_str());
    return selected;
}
