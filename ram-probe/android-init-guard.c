// SPDX-License-Identifier: GPL-2.0-only
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/filter.h>
#include <linux/fs.h>
#include <linux/seccomp.h>
#include <sched.h>
#include <signal.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/prctl.h>
#ifdef ANDROID_REAL_SETUP
#include <sys/sendfile.h>
#endif
#if defined(ANDROID_REAL_SETUP) || defined(ANDROID_TEE_TRACE)
#include <sys/xattr.h>
#endif
#include <sys/stat.h>
#ifdef ANDROID_SECOND_STAGE
#include <linux/magic.h>
#include <sys/statfs.h>
#endif
#include <sys/syscall.h>
#include <sys/sysmacros.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#define ROOT "/android-first-stage"
#define GUARD "/android-device-guard"
#define DEVICES GUARD "/stage"
#define STAGE1 "/system/bin/gta3xlwifi_first_stage_init"
#define STAGE2 "/system/bin/init"

#ifdef ANDROID_REAL_SETUP
#define STAGE2_SOURCE "/android-probe-stop/init"
#define ORIGINAL_INIT_FD 198
#endif

static void die(const char *operation)
{
	perror(operation);
	exit(1);
}

static void require_readonly(const char *device)
{
	int readonly = 0;
	int fd = open(device, O_RDONLY | O_CLOEXEC);

	if (fd < 0 || ioctl(fd, BLKROGET, &readonly) || !readonly) {
		fprintf(stderr, "Block device is unavailable or writable: %s\n", device);
		exit(1);
	}
	close(fd);
}

static void control(const char *path, const char *value)
{
	size_t length = strlen(value);
	int fd = open(path, O_WRONLY | O_CLOEXEC);

	if (fd < 0 || write(fd, value, length) != (ssize_t)length)
		die(path);
	close(fd);
}

static void allow_metadata_read(const char *dev, const char *name)
{
	struct stat info;
	char path[96], rule[80], expected[48], properties[512];
	ssize_t size;
	int fd;

	require_readonly(dev);
	if (stat(dev, &info) || !S_ISBLK(info.st_mode))
		die("read metadata device number");
	snprintf(path, sizeof(path), "/sys/dev/block/%u:%u/uevent",
		 major(info.st_rdev), minor(info.st_rdev));
	fd = open(path, O_RDONLY | O_CLOEXEC);
	if (fd < 0)
		die("open metadata partition properties");
	size = read(fd, properties, sizeof(properties) - 1);
	if (size < 0)
		die("read metadata partition properties");
	close(fd);
	properties[size] = '\0';
	snprintf(expected, sizeof(expected), "\nPARTNAME=%s\n", name);
	if (!strstr(properties, expected)) {
		fprintf(stderr, "Unexpected partition label for %s\n", dev);
		exit(1);
	}
	snprintf(rule, sizeof(rule), "b %u:%u rm\n", major(info.st_rdev),
		 minor(info.st_rdev));
	control(DEVICES "/devices.allow", rule);
	printf("ANDROID_INIT_PROBE: allowed read-only %s (%u:%u)\n",
	       name, major(info.st_rdev), minor(info.st_rdev));
}

#ifdef ANDROID_FULL_APEX
static void allow_verity_devices(void)
{
	FILE *devices = fopen("/proc/devices", "re");
	char line[128], name[80], rule[48];
	unsigned int major_number;
	int block_section = 0;

	if (!devices)
		die("read device-mapper block major");
	while (fgets(line, sizeof(line), devices)) {
		if (!strcmp(line, "Block devices:\n"))
			block_section = 1;
		if (block_section && sscanf(line, "%u %79s", &major_number, name) == 2 &&
		    !strcmp(name, "device-mapper")) {
			fclose(devices);
			snprintf(rule, sizeof(rule), "b %u:* rm\n", major_number);
			control(DEVICES "/devices.allow", rule);
			printf("ANDROID_SERVICES_PROBE: read-only dm devices enabled (major %u)\n",
			       major_number);
			return;
		}
	}
	fclose(devices);
	fputs("No device-mapper block major found\n", stderr);
	exit(1);
}
#endif

static void exclude_block_devices(void)
{
	/* Inherit the devices filter across exec and even if Android mounts /dev. */
	if (mkdir(GUARD, 0700) && errno != EEXIST)
		die("create cgroup mountpoint");
	if (mount("devices", GUARD, "cgroup", MS_NOSUID | MS_NOEXEC | MS_NODEV,
		  "devices"))
		die("mount devices cgroup");
	if (mkdir(DEVICES, 0700))
		die("create isolated devices group");
	/* Start in allow-list mode. A narrower allow cannot undo a wildcard deny. */
	control(DEVICES "/devices.deny", "a\n");
	control(DEVICES "/devices.allow", "c *:* rwm\n");
	allow_metadata_read("/dev/mmcblk0p22", "vbmeta");
	allow_metadata_read("/dev/mmcblk0p14", "misc");
#ifdef ANDROID_APEX_LOOP
	/* APEX packages use software loop devices, never the eMMC major. */
	control(DEVICES "/devices.allow", "b 7:* rwm\n");
	puts("ANDROID_SERVICES_PROBE: allowed loop block devices (major 7)");
#endif
#ifdef ANDROID_FULL_APEX
	allow_verity_devices();
#endif
}

static int protect_readonly(void)
{
	struct sock_filter code[] = {
		BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, nr)),
		BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, __NR_ioctl, 0, 3),
		BPF_STMT(BPF_LD | BPF_W | BPF_ABS,
			 offsetof(struct seccomp_data, args[1])),
		BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, BLKROSET, 0, 1),
		BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM),
		BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW),
	};
	struct sock_fprog filter = {
		.len = sizeof(code) / sizeof(code[0]),
		.filter = code,
	};

#if !defined(ANDROID_REAL_SETUP) && !defined(ANDROID_SECOND_STAGE)
	if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0))
		return -1;
#endif
	/* Real setup uses CAP_SYS_ADMIN to install the filter. no_new_privs
	 * would change the LSM transition under test.
	 */
	return prctl(PR_SET_SECCOMP, SECCOMP_MODE_FILTER, &filter);
}

static void run_first_stage(void)
{
	char *const args[] = { "/init", NULL };
	int fd;
	char target[128];
	ssize_t length;

	control(DEVICES "/cgroup.procs", "0\n");
	fd = open("/dev/mmcblk0p33", O_RDONLY | O_CLOEXEC);
	if (fd >= 0 || errno != EPERM) {
		fprintf(stderr, "The device cgroup did not deny a userdata open\n");
		exit(1);
	}
#ifdef ANDROID_APEX_LOOP
	require_readonly("/dev/mmcblk0p22");
	require_readonly("/dev/mmcblk0p14");
	puts("ANDROID_SERVICES_PROBE: metadata reads verified inside device allow-list");
#endif
	if (protect_readonly())
		die("install read-only seccomp guard");
#ifdef ANDROID_SECOND_STAGE
	puts("ANDROID_SERVICES_PROBE: /data is RAM-backed; persistent userdata denied");
	/* Android uses setns(), which restores the mount namespace root. */
	if (unshare(CLONE_NEWNS) || chdir(ROOT) ||
	    mount(ROOT, "/", NULL, MS_MOVE, NULL) || chroot(".") || chdir("/"))
		die("make Android the mount namespace root");
	if (access("/apex", F_OK) || access("/bootstrap-apex", F_OK))
		die("verify Android APEX mountpoints");
	puts("ANDROID_SERVICES_PROBE: Android is the mount namespace root");
#else
	if (chroot(ROOT) || chdir("/"))
		die("switch to Android system root");
#endif
	length = readlink("/init", target, sizeof(target) - 1);
	if (length < 0)
		die("read Android init link");
	target[length] = '\0';
	if (strcmp(target, STAGE1)) {
		fprintf(stderr, "Unexpected Android init link: %s\n", target);
		exit(1);
	}
	puts("ANDROID_INIT_PROBE: exec original /init as namespace PID 1");
	fflush(stdout);
	execv("/init", args);
	die("exec Android first-stage init");
}

#ifdef ANDROID_REAL_SETUP
static void prepare_labeled_stop(void)
{
	static const char expected[] = "u:object_r:init_exec:s0";
	struct stat info;
	char label[128];
	int real, source, target;
	ssize_t length, copied;
	off_t remaining;

	real = open(ROOT STAGE2, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
	if (real < 0)
		die("open original Android init executable");
	length = fgetxattr(real, "security.selinux", label, sizeof(label) - 1);
	if (length <= 0)
		die("read original Android init label");
	label[length] = '\0';
	if (strcmp(label, expected)) {
		fprintf(stderr, "Unexpected label on original Android init: %s\n", label);
		exit(1);
	}
	if (dup3(real, ORIGINAL_INIT_FD, 0) != ORIGINAL_INIT_FD)
		die("preserve the original init descriptor");
	close(real);

	if (mkdir("/android-probe-stop", 0700) && errno != EEXIST)
		die("create temporary stop mountpoint");
	if (mount("tmpfs", "/android-probe-stop", "tmpfs", MS_NODEV,
		  "size=4m,mode=0700"))
		die("mount temporary stop filesystem");
	source = open("/bin/android-init-stop", O_RDONLY | O_CLOEXEC);
	target = open(STAGE2_SOURCE, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0755);
	if (source < 0 || target < 0 || fstat(source, &info))
		die("create temporary second-stage stop");
	remaining = info.st_size;
	while (remaining > 0) {
		copied = sendfile(target, source, NULL, remaining);
		if (copied <= 0)
			die("copy second-stage stop into tmpfs");
		remaining -= copied;
	}
	if (fsetxattr(target, "security.selinux", expected, sizeof(expected), 0))
		die("label temporary second-stage stop");
	close(target);
	close(source);
	puts("ANDROID_REAL_SETUP: temporary stop labeled init_exec");
}
#else
#define STAGE2_SOURCE "/bin/android-init-stop"
#endif

#ifdef ANDROID_TEE_TRACE
#define STORAGE_STAGE "/android-probe-storage"
#define BLOCK_PREFIX "/dev/block/platform/13500000.dwmmc0/by-name/"

static int is_block_source(const char *line, const char *source)
{
	size_t length = strlen(source);

	return !strncmp(line, source, length) &&
	       (line[length] == ' ' || line[length] == '\t' || line[length] == '\n');
}

enum probe_configuration {
	VENDOR_FSTAB,
	VENDOR_INIT,
	NETD_INIT,
};

static void stage_configuration(const char *path, const char *temporary,
				enum probe_configuration config)
{
	FILE *input, *output;
	struct stat info;
	char label[128], *line = NULL;
	size_t capacity = 0;
	ssize_t label_length;
	int changed = 0;

	input = fopen(path, "re");
	output = fopen(temporary, "wxe");
	if (!input || !output || fstat(fileno(input), &info))
		die("stage diagnostic Android storage configuration");
	label_length = fgetxattr(fileno(input), "security.selinux", label, sizeof(label));
	if (!S_ISREG(info.st_mode) || label_length <= 0 ||
	    fchown(fileno(output), info.st_uid, info.st_gid) ||
	    fchmod(fileno(output), info.st_mode & 0777) ||
	    fsetxattr(fileno(output), "security.selinux", label, label_length, 0))
		die("preserve Android storage configuration metadata");
	while (getline(&line, &capacity, input) >= 0) {
		const char *entry = line + strspn(line, " \t");
		int skip = 0;

		switch (config) {
		case VENDOR_FSTAB:
			skip = is_block_source(entry, BLOCK_PREFIX "cache") ||
			       is_block_source(entry, BLOCK_PREFIX "efs") ||
			       is_block_source(entry, BLOCK_PREFIX "userdata") ||
			       is_block_source(entry, BLOCK_PREFIX "hidden");
			break;
		case VENDOR_INIT:
			skip = is_block_source(entry, "wait " BLOCK_PREFIX "sec_efs") ||
			       is_block_source(entry, "mount ext4 " BLOCK_PREFIX "sec_efs");
			break;
		case NETD_INIT:
			break;
		}

		if (skip) {
			changed++;
			continue;
		}
		if (fputs(line, output) == EOF)
			die("write diagnostic Android storage configuration");
		if (config == NETD_INIT && is_block_source(entry, "service netd1shot")) {
			if (fputs("    stdio_to_kmsg\n", output) == EOF)
				die("enable netd1shot console output");
			changed++;
		}
	}
	free(line);
	if (ferror(input) || fclose(input) || fclose(output))
		die("finish Android storage configuration");
	if (changed != (config == NETD_INIT ? 1 : 4)) {
		fprintf(stderr, "Unexpected number of diagnostic changes in %s: %d\n", path, changed);
		exit(1);
	}
	if (mount(temporary, path, NULL, MS_BIND, NULL) ||
	    mount(NULL, path, NULL, MS_BIND | MS_REMOUNT | MS_RDONLY, NULL))
		die("bind RAM-backed Android storage configuration");
}

static void prepare_ram_storage(void)
{
	if ((mkdir(STORAGE_STAGE, 0700) && errno != EEXIST) ||
	    mount("tmpfs", STORAGE_STAGE, "tmpfs", MS_NODEV | MS_NOSUID | MS_NOEXEC,
		  "size=2m,mode=0700"))
		die("create temporary Android storage configuration mount");
	stage_configuration(ROOT "/vendor/etc/fstab.exynos7904",
			    STORAGE_STAGE "/fstab", VENDOR_FSTAB);
	stage_configuration(ROOT "/vendor/etc/init/init.exynos7904.rc",
			    STORAGE_STAGE "/init.rc", VENDOR_INIT);
#ifdef ANDROID_FULL_APEX
	stage_configuration(ROOT "/system/etc/init/netd.rc",
			    STORAGE_STAGE "/netd.rc", NETD_INIT);
	puts("ANDROID_SERVICES_PROBE: netd1shot stdout and stderr directed to kernel log");
#endif
	puts("ANDROID_SERVICES_PROBE: physical cache, EFS and userdata mount waits removed in RAM");
}
#endif

int main(int argc, char **argv)
{
	const struct timespec delay = { .tv_nsec = 100000000 };
	int status, tick;
	pid_t child, waited;
	int namespaces = CLONE_NEWNS | CLONE_NEWPID;
#ifdef ANDROID_SECOND_STAGE
	struct statfs data;

	namespaces |= CLONE_NEWNET | CLONE_NEWIPC;
#endif

	if (argc == 2 && !strcmp(argv[1], "--self-test")) {
		int fd = open("/dev/null", O_RDONLY | O_CLOEXEC);

		return fd < 0 || protect_readonly() ||
			ioctl(fd, BLKROSET, NULL) != -1 || errno != EPERM;
	}
	if (argc != 1)
		return 2;
	require_readonly("/dev/mmcblk0p25");
	require_readonly("/dev/mmcblk0p26");
	require_readonly("/dev/mmcblk0p33");
	if (unshare(namespaces) ||
	    mount(NULL, "/", NULL, MS_REC | MS_PRIVATE, NULL))
		die("isolate mounts and PID namespace");
	if (mkdir(ROOT, 0755) && errno != EEXIST)
		die("create Android root mountpoint");
	if (mount("/dev/mmcblk0p25", ROOT, "ext4", MS_RDONLY, "noload") ||
	    mount("/dev/mmcblk0p26", ROOT "/vendor", "ext4", MS_RDONLY, "noload"))
		die("mount read-only system and vendor");
#ifdef ANDROID_SECOND_STAGE
#ifdef ANDROID_FULL_APEX
	const char *data_options = "size=640m,mode=0771,uid=1000,gid=1000";
#else
	const char *data_options = "size=192m,mode=0771,uid=1000,gid=1000";
#endif
	if (mount("tmpfs", ROOT "/data", "tmpfs", MS_NODEV | MS_NOSUID, data_options) ||
	    statfs(ROOT "/data", &data))
		die("mount and inspect RAM-backed data");
	if (data.f_type != TMPFS_MAGIC) {
		fputs("Unexpected filesystem at diagnostic /data\n", stderr);
		return 1;
	}
#ifdef ANDROID_TEE_TRACE
	prepare_ram_storage();
#endif
#else
#ifdef ANDROID_REAL_SETUP
	prepare_labeled_stop();
#endif
	if (mount(STAGE2_SOURCE, ROOT STAGE2, NULL, MS_BIND, NULL))
		die("install second-stage stop");
#ifndef ANDROID_REAL_SETUP
	if (mount(NULL, ROOT STAGE2, NULL, MS_BIND | MS_REMOUNT | MS_RDONLY, NULL))
		die("make second-stage stop read-only");
#endif
#endif
	exclude_block_devices();

	child = fork();
	if (child < 0)
		die("fork Android namespace PID 1");
	if (!child)
		run_first_stage();
#ifdef ANDROID_REAL_SETUP
	close(ORIGINAL_INIT_FD);
#endif
	for (tick = 0; tick < 250; tick++) {
		waited = waitpid(child, &status, WNOHANG);
		if (waited == child) {
			if (WIFEXITED(status)) {
				printf("ANDROID_INIT_PROBE: child exit=%d\n", WEXITSTATUS(status));
				return WEXITSTATUS(status);
			}
			printf("ANDROID_INIT_PROBE: child signal=%d\n", WTERMSIG(status));
			return 1;
		}
		if (waited < 0)
			die("wait for Android first stage");
		nanosleep(&delay, NULL);
	}
	fputs("ANDROID_INIT_PROBE: timed out waiting for Android init\n", stderr);
	if (kill(child, SIGKILL))
		perror("stop Android init namespace");
	return 1;
}
