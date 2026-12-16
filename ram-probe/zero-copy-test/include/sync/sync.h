#pragma once
#include <errno.h>
#include <poll.h>
static inline int sync_wait(int fd, int timeout)
{
    struct pollfd p = { .fd = fd, .events = POLLIN };
    int rc = poll(&p, 1, timeout);
    if (rc > 0)
        return 0;
    if (rc == 0)
        errno = ETIME;
    return -1;
}
