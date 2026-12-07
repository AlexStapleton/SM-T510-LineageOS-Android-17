// SPDX-License-Identifier: GPL-2.0-only
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define ORIGINAL_INIT_FD 198

extern char **environ;

static int log_marker(const char *message)
{
	size_t length = strlen(message);
	int fd = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);

	if (fd < 0)
		return -1;
	if (write(fd, message, length) != (ssize_t)length) {
		close(fd);
		return -1;
	}
	close(fd);
	return 0;
}

int main(int argc, char **argv)
{
	char *const setup_args[] = { "/system/bin/init", "selinux_setup", NULL };
	char context[128], message[224];
	struct stat file;
	ssize_t length;
	int fd;

	if (getpid() != 1 || argc != 2)
		return 2;
	if (!strcmp(argv[1], "selinux_setup")) {
		if (fstat(ORIGINAL_INIT_FD, &file) || !S_ISREG(file.st_mode))
			return 3;
		if (fcntl(ORIGINAL_INIT_FD, F_SETFD, FD_CLOEXEC) < 0)
			return 3;
		if (log_marker("ANDROID_REAL_SETUP: executing original Android SELinux setup\n"))
			return 3;
		execveat(ORIGINAL_INIT_FD, "", setup_args, environ, AT_EMPTY_PATH);
		log_marker("ANDROID_REAL_SETUP: could not execute original Android init\n");
		return 3;
	}
	if (strcmp(argv[1], "second_stage"))
		return 2;
	fd = open("/proc/self/attr/current", O_RDONLY | O_CLOEXEC);
	if (fd < 0) {
		log_marker("ANDROID_REAL_SETUP: second_stage reached but current context could not be opened\n");
		return 4;
	}
	length = read(fd, context, sizeof(context) - 1);
	close(fd);
	if (length < 1)
		return 4;
	context[length] = '\0';
	context[strcspn(context, "\r\n")] = '\0';
	snprintf(message, sizeof(message),
		 "ANDROID_REAL_SETUP: second_stage context=%s; stopped before services\n",
		 context);
	if (log_marker(message))
		return 4;
	return strcmp(context, "u:r:init:s0") ? 4 : 0;
}
