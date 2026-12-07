// SPDX-License-Identifier: GPL-2.0-only
#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#define POLICY "/vendor/etc/selinux/precompiled_sepolicy"
#define MAX_POLICY_SIZE (8 * 1024 * 1024)

static void die(const char *operation)
{
	perror(operation);
	exit(1);
}

static int first_line(const char *path, char *line, size_t length)
{
	FILE *file = fopen(path, "r");

	if (!file) {
		if (errno == ENOENT)
			return 0;
		die(path);
	}
	if (!fgets(line, length, file))
		die(path);
	fclose(file);
	line[strcspn(line, "\r\n")] = '\0';
	return 1;
}

static void verify_policy_inputs(void)
{
	static const struct {
		const char *component;
		const char *system_hash;
	} inputs[] = {
		{ "plat", "/system/etc/selinux/plat_sepolicy_and_mapping.sha256" },
		{ "system_ext", "/system_ext/etc/selinux/system_ext_sepolicy_and_mapping.sha256" },
		{ "product", "/product/etc/selinux/product_sepolicy_and_mapping.sha256" },
	};
	char path[160], system_line[96], vendor_line[96];
	int have_system, have_vendor;
	size_t i;

	for (i = 0; i < sizeof(inputs) / sizeof(inputs[0]); i++) {
		snprintf(path, sizeof(path), POLICY ".%s_sepolicy_and_mapping.sha256",
			 inputs[i].component);
		have_system = first_line(inputs[i].system_hash, system_line, sizeof(system_line));
		have_vendor = first_line(path, vendor_line, sizeof(vendor_line));
		if (have_system != have_vendor ||
		    (have_system && (strlen(system_line) != 64 ||
				     strcmp(system_line, vendor_line)))) {
			fprintf(stderr, "ANDROID_POLICY_PROBE: %s policy digest mismatch\n",
				inputs[i].component);
			exit(1);
		}
		/* The platform policy is required. Optional partitions can be absent. */
		if (!i && !have_system) {
			fputs("ANDROID_POLICY_PROBE: missing platform policy digest\n", stderr);
			exit(1);
		}
		printf("ANDROID_POLICY_PROBE: %s digest %s\n", inputs[i].component,
		       have_system ? "matched" : "absent on both images");
	}
}

int main(int argc, char **argv)
{
	const char done[] = "ANDROID_POLICY_PROBE: kernel accepted the installed policy; stopped before second-stage init\n";
	FILE *policy;
	struct stat st;
	unsigned char *bytes;
	int load, log, result;
	ssize_t written;

	if (getpid() != 1 || argc < 2 || strcmp(argv[1], "selinux_setup"))
		return 2;
	setvbuf(stdout, NULL, _IOLBF, 0);
	puts("ANDROID_POLICY_PROBE: intercepted selinux_setup");
	if (!access("/odm/etc/selinux/precompiled_sepolicy", R_OK)) {
		fputs("ANDROID_POLICY_PROBE: ODM policy takes precedence; stop before loading\n", stderr);
		return 1;
	}
	verify_policy_inputs();
	policy = fopen(POLICY, "rb");
	if (!policy || fstat(fileno(policy), &st))
		die("open installed compiled SELinux policy");
	if (st.st_size <= 0 || st.st_size > MAX_POLICY_SIZE) {
		fputs("ANDROID_POLICY_PROBE: unexpected policy size\n", stderr);
		return 1;
	}
	bytes = malloc(st.st_size);
	if (!bytes || fread(bytes, 1, st.st_size, policy) != (size_t)st.st_size)
		die("read installed compiled SELinux policy");
	fclose(policy);

	load = open("/sys/fs/selinux/load", O_WRONLY | O_CLOEXEC);
	if (load < 0)
		die("open selinuxfs policy loader");
	log = open("/dev/kmsg", O_WRONLY | O_CLOEXEC);
	printf("ANDROID_POLICY_PROBE: loading %lld bytes; kernel audit will record a successful commit\n",
	       (long long)st.st_size);
	written = write(load, bytes, st.st_size);
	result = errno;
	close(load);
	free(bytes);
	if (written != st.st_size) {
		errno = written < 0 ? result : EIO;
		die("load installed SELinux policy");
	}
	fputs(done, stdout);
	if (log >= 0) {
		if (write(log, done, sizeof(done) - 1) < 0)
			perror("post-load kernel log (audit may still contain result)");
		close(log);
	}
	return 0;
}
