// SPDX-License-Identifier: GPL-2.0-only
#include <fcntl.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv)
{
	int fd;
	char message[192];

	if (getpid() != 1 || argc < 2 || strcmp(argv[1], "selinux_setup"))
		return 2;
	snprintf(message, sizeof(message),
		 "ANDROID_INIT_PROBE: reached selinux_setup handoff; stopped before second-stage init\n");
	fputs(message, stdout);
	fd = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
	if (fd >= 0) {
		if (write(fd, message, strlen(message)) < 0)
			perror("record Android init handoff in kernel log");
		close(fd);
	}
	return 0;
}
