// SPDX-License-Identifier: GPL-2.0
#include <drm/drm.h>
#include <drm/drm_fourcc.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#ifdef SMT510_LIVE_UI
#include <errno.h>
#include <stddef.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#endif

#ifdef SMT510_ANDROID_BUFFER
#include <linux/dma-buf.h>
#include <vndk/hardware_buffer.h>
#endif

static int find_panel(int fd, struct drm_mode_crtc *target, uint32_t *connector)
{
	char name[32] = "";
	struct drm_version version = { .name = name, .name_len = sizeof(name) - 1 };
	uint32_t crtcs[1];
	struct drm_mode_card_res resources = {
		.crtc_id_ptr = (uintptr_t)crtcs, .count_crtcs = 1,
		.connector_id_ptr = (uintptr_t)connector, .count_connectors = 1,
	};
	struct drm_mode_get_connector display = { 0 };
	struct drm_mode_modeinfo modes[8];

	if (ioctl(fd, DRM_IOCTL_VERSION, &version) ||
	    ioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &resources))
		return perror("query DRM device"), -1;
	if (strcmp(name, "simpledrm") || resources.count_crtcs != 1 ||
	    resources.count_connectors != 1) {
		fprintf(stderr, "Unexpected DRM device: %s, %u CRTCs, %u connectors\n",
			name, resources.count_crtcs, resources.count_connectors);
		return -1;
	}

	display.connector_id = *connector;
	if (ioctl(fd, DRM_IOCTL_MODE_GETCONNECTOR, &display))
		return perror("probe DRM connector"), -1;
	display.modes_ptr = (uintptr_t)modes;
	display.count_modes = sizeof(modes) / sizeof(modes[0]);
	display.count_props = 0;
	display.count_encoders = 0;
	if (ioctl(fd, DRM_IOCTL_MODE_GETCONNECTOR, &display))
		return perror("read DRM modes"), -1;
	if (display.connection != 1 || display.count_modes > sizeof(modes) / sizeof(modes[0]))
		return fputs("Unexpected DRM connector state\n", stderr), -1;
	for (unsigned int i = 0; i < display.count_modes; ++i) {
		if (modes[i].hdisplay == 1200 && modes[i].vdisplay == 1920) {
			target->crtc_id = crtcs[0];
			target->mode = modes[i];
			target->mode_valid = 1;
			target->count_connectors = 1;
			target->set_connectors_ptr = (uintptr_t)connector;
			return 0;
		}
	}

	return fputs("1200x1920 DRM mode missing\n", stderr), -1;
}

#if !defined(SMT510_LIVE_UI) || defined(SMT510_COMPARE_UI)
static void paint_pattern(void *pixels, unsigned int pitch)
{
	const uint32_t colors[] = { 0xffff0000, 0xff00ff00, 0xff0000ff };

	for (unsigned int y = 0; y < 1920; ++y) {
		uint32_t *row = (uint32_t *)((char *)pixels + (size_t)y * pitch);

		for (unsigned int x = 0; x < 1200; ++x)
			row[x] = (y >= 910 && y < 1010) ? 0xffffffff : colors[x / 400];
	}
}
#endif

#ifndef SMT510_LIVE_UI
#ifndef SMT510_ANDROID_BUFFER
static int fill_pattern(int fd, const struct drm_mode_create_dumb *buffer)
{
	struct drm_mode_map_dumb map = { .handle = buffer->handle };

	if (buffer->pitch % 4 || buffer->pitch < buffer->width * 4 ||
	    buffer->size < (uint64_t)buffer->pitch * buffer->height)
		return fputs("Unexpected DRM buffer geometry\n", stderr), -1;
	if (ioctl(fd, DRM_IOCTL_MODE_MAP_DUMB, &map))
		return perror("map DRM buffer"), -1;
	char *pixels = mmap(NULL, buffer->size, PROT_READ | PROT_WRITE, MAP_SHARED,
			    fd, map.offset);
	if (pixels == MAP_FAILED)
		return perror("mmap DRM buffer"), -1;
	paint_pattern(pixels, buffer->pitch);
	if (munmap(pixels, buffer->size))
		return perror("unmap DRM buffer"), -1;
	return 0;
}
#else
static int import_android_buffer(int fd, AHardwareBuffer **buffer,
				 struct drm_mode_fb_cmd2 *framebuffer)
{
	AHardwareBuffer_Desc desc = {
		.width = 1200, .height = 1920, .layers = 1,
		.format = AHARDWAREBUFFER_FORMAT_B8G8R8A8_UNORM,
		.usage = AHARDWAREBUFFER_USAGE_CPU_WRITE_OFTEN |
			 AHARDWAREBUFFER_USAGE_GPU_FRAMEBUFFER,
	};
	struct drm_prime_handle prime = { 0 };
	struct dma_buf_sync sync = { .flags = DMA_BUF_SYNC_START | DMA_BUF_SYNC_READ };
	void *pixels = NULL;
	int result = AHardwareBuffer_allocate(&desc, buffer);

	if (result)
		return fprintf(stderr, "SMT510_ANDROID_DRM: allocation result=%d\n", result), -1;
	AHardwareBuffer_describe(*buffer, &desc);
	if (desc.width != 1200 || desc.height != 1920 || desc.layers != 1 ||
	    desc.format != AHARDWAREBUFFER_FORMAT_B8G8R8A8_UNORM ||
	    desc.stride < 1200 || desc.stride > 16384)
		return fputs("Unexpected Android framebuffer description\n", stderr), -1;
	result = AHardwareBuffer_lock(*buffer, AHARDWAREBUFFER_USAGE_CPU_WRITE_OFTEN,
				      -1, NULL, &pixels);
	if (result)
		return fprintf(stderr, "SMT510_ANDROID_DRM: lock result=%d\n", result), -1;
	paint_pattern(pixels, desc.stride * 4);
	result = AHardwareBuffer_unlock(*buffer, NULL);
	if (result)
		return fprintf(stderr, "SMT510_ANDROID_DRM: unlock result=%d\n", result), -1;
	const native_handle_t *handle = AHardwareBuffer_getNativeHandle(*buffer);
	if (!handle || handle->numFds < 1)
		return fputs("Android buffer has no DMA-BUF descriptor\n", stderr), -1;

	prime.fd = handle->data[0];
	printf("SMT510_ANDROID_DRM: allocated BGRA8888, stride=%u, handle fds=%d\n",
	       desc.stride, handle->numFds);
	pixels = mmap(NULL, desc.stride * 4, PROT_READ, MAP_SHARED, prime.fd, 0);
	if (pixels == MAP_FAILED)
		return perror("map Android DMA-BUF at offset zero"), -1;
	if (ioctl(prime.fd, DMA_BUF_IOCTL_SYNC, &sync)) {
		perror("begin Android DMA-BUF read");
		munmap(pixels, desc.stride * 4);
		return -1;
	}
	const uint32_t *first_row = pixels;
	int matches = first_row[0] == 0xffff0000 && first_row[400] == 0xff00ff00 &&
		      first_row[800] == 0xff0000ff;
	sync.flags = DMA_BUF_SYNC_END | DMA_BUF_SYNC_READ;
	result = ioctl(prime.fd, DMA_BUF_IOCTL_SYNC, &sync);
	munmap(pixels, desc.stride * 4);
	if (result)
		return perror("end Android DMA-BUF read"), -1;
	if (!matches)
		return fputs("Android DMA-BUF layout does not match the linear pattern\n", stderr), -1;
	if (ioctl(fd, DRM_IOCTL_PRIME_FD_TO_HANDLE, &prime))
		return perror("import Android DMA-BUF into DRM"), -1;
	framebuffer->handles[0] = prime.handle;
	framebuffer->pitches[0] = desc.stride * 4;
	puts("SMT510_ANDROID_DRM: PRIME import passed");
	return 0;
}
#endif

int main(void)
{
#ifdef SMT510_ANDROID_BUFFER
	AHardwareBuffer *buffer = NULL;
#else
	struct drm_mode_create_dumb buffer = { .width = 1200, .height = 1920, .bpp = 32 };
#endif
	struct drm_mode_fb_cmd2 framebuffer = {
		.width = 1200, .height = 1920, .pixel_format = DRM_FORMAT_XRGB8888,
	};
	struct drm_mode_crtc target = { 0 }, original = { 0 };
	uint32_t connector;
	int status = 1;
	int fd = open("/dev/dri/card0", O_RDWR | O_CLOEXEC);

	setvbuf(stdout, NULL, _IONBF, 0);
	if (fd < 0)
		return perror("open /dev/dri/card0"), 1;
	if (find_panel(fd, &target, &connector))
		goto close_device;
	original.crtc_id = target.crtc_id;
	if (ioctl(fd, DRM_IOCTL_MODE_GETCRTC, &original)) {
		perror("save DRM CRTC");
		goto close_device;
	}
#ifdef SMT510_ANDROID_BUFFER
	if (import_android_buffer(fd, &buffer, &framebuffer))
		goto close_device;
#else
	if (ioctl(fd, DRM_IOCTL_MODE_CREATE_DUMB, &buffer)) {
		perror("create DRM buffer");
		goto close_device;
	}

	if (fill_pattern(fd, &buffer))
		goto close_device;
	framebuffer.handles[0] = buffer.handle;
	framebuffer.pitches[0] = buffer.pitch;
#endif
	if (ioctl(fd, DRM_IOCTL_MODE_ADDFB2, &framebuffer)) {
		perror("add DRM framebuffer");
		goto close_device;
	}
	target.fb_id = framebuffer.fb_id;
	if (ioctl(fd, DRM_IOCTL_MODE_SETCRTC, &target)) {
		perror("present DRM pattern");
		goto close_device;
	}
	printf("SMT510_DRM_PATTERN: modeset accepted, connector=%u crtc=%u fb=%u pitch=%u, holding 25 seconds\n",
	       connector, target.crtc_id, target.fb_id, framebuffer.pitches[0]);
	fflush(stdout);
	sleep(25);

	if (original.mode_valid && original.fb_id) {
		original.set_connectors_ptr = (uintptr_t)&connector;
		original.count_connectors = 1;
	} else {
		original.fb_id = 0;
		original.mode_valid = 0;
	}
	if (ioctl(fd, DRM_IOCTL_MODE_SETCRTC, &original))
		perror("restore previous DRM CRTC");
	else {
		puts("SMT510_DRM_PATTERN: previous CRTC state restored");
		status = 0;
	}

close_device:
	close(fd); /* DRM releases this file's framebuffer and dumb handle. */
#ifdef SMT510_ANDROID_BUFFER
	if (buffer)
		AHardwareBuffer_release(buffer);
#endif
	return status;
}
#else
enum { WIDTH = 1200, HEIGHT = 1920, LIVE_SECONDS = 55 };

struct live_fb {
	struct drm_mode_fb_cmd2 fb;
	void *pixels;
	size_t size;
};

static int create_live_fb(int fd, struct live_fb *output)
{
	struct drm_mode_create_dumb buffer = { .width = WIDTH, .height = HEIGHT, .bpp = 32 };
	struct drm_mode_map_dumb map = { 0 };

	if (ioctl(fd, DRM_IOCTL_MODE_CREATE_DUMB, &buffer))
		return perror("allocate live framebuffer"), -1;
	if (buffer.pitch % 4 || buffer.pitch < WIDTH * 4 ||
	    buffer.size < (uint64_t)buffer.pitch * HEIGHT)
		return fputs("Unexpected live framebuffer layout\n", stderr), -1;
	output->fb = (struct drm_mode_fb_cmd2) {
		.width = WIDTH, .height = HEIGHT, .pixel_format = DRM_FORMAT_XRGB8888,
		.handles = { buffer.handle }, .pitches = { buffer.pitch },
	};
	if (ioctl(fd, DRM_IOCTL_MODE_ADDFB2, &output->fb))
		return perror("add live framebuffer"), -1;
	map.handle = buffer.handle;
	if (ioctl(fd, DRM_IOCTL_MODE_MAP_DUMB, &map))
		return perror("map live framebuffer"), -1;
	void *pixels = mmap64(NULL, buffer.size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, map.offset);
	if (pixels == MAP_FAILED)
		return perror("mmap live framebuffer"), -1;
	output->pixels = pixels;
	output->size = buffer.size;
	return 0;
}

#ifndef SMT510_COMPOSER
static int read_exact(int fd, void *buffer, size_t size)
{
	char *next = buffer;

	while (size) {
		ssize_t count = read(fd, next, size);
		if (count < 0 && errno == EINTR)
			continue;
		if (count <= 0)
			return -1;
		next += count;
		size -= count;
	}
	return 0;
}

static const struct sockaddr_un preview_socket = {
	.sun_family = AF_UNIX, .sun_path = "\0smt510_live_preview",
};
static const socklen_t preview_socket_size =
	offsetof(struct sockaddr_un, sun_path) + sizeof("smt510_live_preview");

static int serve_preview(void)
{
	int server = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
	if (server < 0)
		return perror("create preview socket"), -1;
	if (bind(server, (const struct sockaddr *)&preview_socket, preview_socket_size) ||
	    listen(server, 1)) {
		perror("listen for Android frames");
		close(server);
		return -1;
	}
	int stream = accept4(server, NULL, NULL, SOCK_CLOEXEC);
	close(server);
	if (stream < 0)
		return perror("accept Android frames"), -1;
	struct ucred peer;
	socklen_t peer_size = sizeof(peer);
	struct timeval timeout = { .tv_sec = 8 };
	if (getsockopt(stream, SOL_SOCKET, SO_PEERCRED, &peer, &peer_size) ||
	    peer.uid != 2000 || setsockopt(stream, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout))) {
		fputs("Unexpected Android capture peer\n", stderr);
		close(stream);
		return -1;
	}
	return stream;
}

static int capture_preview(void)
{
	int stream = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
	if (stream < 0)
		return perror("create capture socket"), 1;
	int result;
	for (unsigned int attempt = 0; ; ++attempt) {
		result = connect(stream, (const struct sockaddr *)&preview_socket, preview_socket_size);
		if (!result || attempt == 20 || errno != ECONNREFUSED)
			break;
		usleep(100000);
	}
	if (result)
		return perror("connect to DRM preview"), 1;
	for (;;) {
		int status;
		pid_t child = fork();
		if (child == 0) {
			if (dup2(stream, STDOUT_FILENO) < 0)
				_exit(126);
			close(stream);
			execl("/system/bin/screencap", "screencap", (char *)NULL);
			_exit(127);
		}
		if (child < 0 || waitpid(child, &status, 0) != child)
			return perror("run Android screencap"), 1;
		if (!WIFEXITED(status) || WEXITSTATUS(status))
			return WIFEXITED(status) ? WEXITSTATUS(status) : 1;
		usleep(200000);
	}
}

static int read_live_frame(int stream, struct live_fb *output, unsigned int *nonblack)
{
	uint32_t header[4], row[WIDTH];
	*nonblack = 0;
	if (read_exact(stream, header, sizeof(header)))
		return fputs("SurfaceFlinger frame header missing\n", stderr), -1;
	if (header[0] != WIDTH || header[1] != HEIGHT ||
	    (header[2] != 1 && header[2] != 2 && header[2] != 5)) {
		fprintf(stderr, "Unexpected capture format %ux%u format=%u\n",
			header[0], header[1], header[2]);
		return -1;
	}
	for (unsigned int y = 0; y < HEIGHT; ++y) {
		if (read_exact(stream, row, sizeof(row)))
			return fputs("SurfaceFlinger frame truncated\n", stderr), -1;
		uint32_t *destination = (uint32_t *)((char *)output->pixels + y * output->fb.pitches[0]);
		for (unsigned int x = 0; x < WIDTH; ++x) {
			uint32_t pixel = row[x];
#ifdef SMT510_COMPARE_UI
			if (pixel & 0xf8f8f8)
				++*nonblack;
#endif
			destination[x] = header[2] == 5 ? pixel & 0xffffff :
				((pixel & 0xff) << 16) | (pixel & 0xff00) | ((pixel >> 16) & 0xff);
		}
	}
	return 0;
}

#ifdef SMT510_COMPARE_UI
static unsigned int paint_comparison(struct live_fb *buffer, time_t seconds)
{
	if (seconds < 12) {
		paint_pattern(buffer->pixels, buffer->fb.pitches[0]);
		return 1;
	}
	if (seconds < 32)
		return 2;

	/* Visible even if the captured frame is completely black. */
	for (unsigned int y = 24; y < 264; ++y) {
		uint32_t *row = (uint32_t *)((char *)buffer->pixels + y * buffer->fb.pitches[0]);
		for (unsigned int x = 24; x < 264; ++x)
			row[x] = ((x / 30 + y / 30) % 2) ? 0xff00ff : 0xffffff;
	}
	return 4;
}
#endif

int main(int argc, char **argv)
{
	struct drm_mode_crtc target = { 0 }, original = { 0 };
	struct live_fb buffers[2] = { 0 };
	uint32_t connector;
	unsigned int frames = 0;
#ifdef SMT510_COMPARE_UI
	unsigned int phases = 0, max_nonblack = 0;
#endif
	int status = 2, stream = -1;
	struct timespec start, now;

	setvbuf(stdout, NULL, _IONBF, 0);
	if (argc == 2 && !strcmp(argv[1], "capture"))
		return capture_preview();
	if (argc != 1)
		return 1;
	int fd = open("/dev/dri/card0", O_RDWR | O_CLOEXEC);
	if (fd < 0)
		return perror("open live DRM device"), 1;
	if (find_panel(fd, &target, &connector))
		goto done;
	original.crtc_id = target.crtc_id;
	if (ioctl(fd, DRM_IOCTL_MODE_GETCRTC, &original)) {
		perror("save live DRM CRTC");
		goto done;
	}
	if (create_live_fb(fd, &buffers[0]) || create_live_fb(fd, &buffers[1]))
		goto done;
	status = 3;
	stream = serve_preview();
	if (stream < 0)
		goto done;
	if (clock_gettime(CLOCK_MONOTONIC, &start))
		goto done;
	now = start;
	do {
		struct live_fb *buffer = &buffers[frames % 2];
		unsigned int nonblack;
		status = 4;
		if (read_live_frame(stream, buffer, &nonblack))
			goto restore;
#ifdef SMT510_COMPARE_UI
		unsigned int phase = paint_comparison(buffer, now.tv_sec - start.tv_sec);
		if (phase != 1 && nonblack > max_nonblack)
			max_nonblack = nonblack;
#endif
		target.fb_id = buffer->fb.fb_id;
		if (ioctl(fd, DRM_IOCTL_MODE_SETCRTC, &target)) {
			perror("present SurfaceFlinger frame");
			status = 5;
			goto restore;
		}
#ifdef SMT510_COMPARE_UI
		phases |= phase;
#endif
		if (++frames == 1)
			puts("SMT510_LIVE_UI: first SurfaceFlinger frame submitted");
		if (clock_gettime(CLOCK_MONOTONIC, &now))
			goto restore;
	} while (now.tv_sec - start.tv_sec < LIVE_SECONDS);
#ifdef SMT510_COMPARE_UI
	/* Init records the result even when service stdout is unavailable. */
	if (phases != 7)
		status = 7;
	else if (!max_nonblack)
		status = 10;
	else if (max_nonblack < WIDTH * HEIGHT / 100)
		status = 11;
	else
		status = 12;
#else
	status = 0;
#endif

restore:
	if (frames) {
		if (original.mode_valid && original.fb_id) {
			original.count_connectors = 1;
			original.set_connectors_ptr = (uintptr_t)&connector;
		} else {
			original.fb_id = 0;
			original.mode_valid = 0;
		}
		if (ioctl(fd, DRM_IOCTL_MODE_SETCRTC, &original)) {
			perror("restore live DRM CRTC");
			status = 6;
		}
	}
	printf("SMT510_LIVE_UI: submitted %u frames, status=%d\n", frames, status);
done:
	if (stream >= 0)
		close(stream);
	for (unsigned int i = 0; i < 2; ++i)
		if (buffers[i].pixels)
			munmap(buffers[i].pixels, buffers[i].size);
	close(fd);
	return status;
}
#endif
#endif
