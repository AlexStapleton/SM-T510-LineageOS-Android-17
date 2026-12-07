# Build the 6.18 Android diagnostic

The build recipe uses upstream Linux 6.18.66, the staged SM-T510 board patch and config, and the exact Exynos Trustonic source from the working LineageOS release. The generated artifact is a Boot-only bring-up image for the verified LineageOS 24 baseline. It retains the temporary storage and device guards and includes the built-in firewall configuration from the latest test. [Baseline ROM](https://github.com/oddhap/android_build_samsung_gta3xlwifi/releases/tag/lineage-24.0-20261128-1795896794)

Build on Linux or WSL 2 with an ARM64 GNU cross compiler and binutils, GNU make, Git, Python 3, `bc`, flex, bison, OpenSSL and libelf headers, `dtc` and `fdtget`, `cpio`, `xz`, `unzip`, `flock`, and Android `mkbootimg` and `unpack_bootimg`. The hardware-tested images used Ubuntu GCC 13.3.0. Install the AOSP packaging tools with their Python dependencies if the distribution wrappers need them. Keep the checkout in the Linux filesystem for compilation. [AOSP packaging tools](https://android.googlesource.com/platform/system/tools/mkbootimg/)

Download the verified Linux and uniLoader archives and place a statically linked ARM64 BusyBox with `blockdev`, `mount`, `setsid`, `sha256sum`, and the standard shell applets at `inputs/busybox-arm64`. The BusyBox used in the tested images had SHA-256 `c162688974b9c56ecc9cfaaba2310f545a0bccca75752f5d84b79b6420f1d70b`. A different compatible BusyBox changes the output hash and needs a new boot test.

```sh
mkdir -p inputs
curl -fL https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-6.18.66.tar.xz -o inputs/linux-6.18.66.tar.xz
curl -fL https://codeload.github.com/Mollomm1/uniLoader/zip/1aacd27f36b97acd0b4e006be9cae5651d7fdaa4 -o inputs/uniLoader.zip
sha256sum -c configs/public-inputs.sha256
bash scripts/build-diagnostic.sh
```

The script verifies the 51 Trustonic files against the pinned Git blob IDs, applies the board patch, builds the kernel and device tree, and validates the packaged Android header, alignment, payload and memory ranges. Look for `runs/android-netfilter/boot-6.18-ram-probe.img`, `kernel.config`, and the printed SHA-256 values. Save the build output with test evidence. A packaging smoke test from the published checkout verified all 51 Trustonic source files and repackaged the last hardware-tested kernel with the pinned loader. The resulting 30,070,784-byte image passed all Boot header and layout checks. A clean kernel rebuild from the published recipe and a boot of its output remain to be verified.

Before running the image on hardware, read [Recovery](recovery.md). The Windows serial collector uses `-AndroidServices -TrustonicProbe` for this build. It probes the real Trustonic firmware only after the USB console appears. Keep persistent userdata blocked until the storage-validation milestones are met.
