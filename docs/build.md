# Build the 6.18 Android diagnostic

For the current guarded desktop, see the [combined boot procedure](first-rom-boot.md) and [atomic display candidate](first-rom-boot.md#atomic-presentation-candidate-15-december). The basic diagnostic below predates the desktop build. Reproducing the latest package requires previously staged build outputs.

The build recipe uses upstream Linux 6.18.66, the staged SM-T510 board patch and config, and the exact Exynos Trustonic source from the working LineageOS release. The generated artifact is a Boot-only bring-up image for the verified LineageOS 24 baseline. It retains the temporary storage and device guards and includes the built-in firewall configuration from the earlier firewall test. [Baseline ROM](https://github.com/oddhap/android_build_samsung_gta3xlwifi/releases/tag/lineage-24.0-20261128-1795896794)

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

## Compile-check the desktop kernel patches

`scripts/check-desktop-kernel.sh` extracts a separate 6.18.66 tree under `build/desktop-kernel-check`. It applies the board patch and the twelve `linux-6.18-*` patches, then builds `Image` and the thermistor device tree with the base and networking preflight configs. It fails on any compiler warning or error. The script does not stage Trustonic or Mali kbase and does not package Boot. Its output is a compile check only and is not for the tablet.

Patch order does not affect the result. Only five files are touched by more than one patch, each by exactly two. `linux-6.18-t510-pack-telemetry.patch` applies only after `linux-6.18-desktop.patch`, and `linux-6.18-cache-trace.patch` only after `linux-6.18-t510-ion-dma-heap.patch`. The two RPMB pairs, on `dw_mmc.c` and on `block.c`, apply in either order. On 16 December the script's order and an order that reverses every unconstrained choice gave byte-identical source trees. The order used for the tested desktop kernels was not recorded, so this rules order out as a source of difference. What remains unknown is which subset of these patches each tested kernel included. The RPMB trace patches, for example, came from specific diagnostic runs. Compare the local `kbase-guarded-desktop-kernel` and `kbase-guarded-display-cache-kernel` configs and logs before treating the full set as the release recipe.

On 16 December the check passed on Ubuntu 24.04 with GCC 13.3.0 and produced no warnings. The 29,223,424-byte `Image` is not comparable with tested Boot images, because it omits Trustonic and Mali and uses a different config set.

`ram-probe/zero-copy-test/run.sh <arm64 Image> <pass|no-xbgr>` runs the composer post path under QEMU against a T510-shaped simpledrm, then checks every scanout pixel. It needs `qemu-system-aarch64`, `dtc`, `cpio` and the ARM64 cross compiler. The kernel needs PL011 console, initramfs, devtmpfs, `DRM_SIMPLEDRM`, `DMABUF_HEAPS_SYSTEM`, `SYNC_FILE` and `DEVMEM` without `STRICT_DEVMEM`. [Results](first-rom-boot.md#single-copy-presentation-16-december)

When applying patches to a kernel tree inside this checkout, set `GIT_CEILING_DIRECTORIES` as the check script does. Otherwise `git apply` treats the tree as a subdirectory of this repository and silently skips every path, while still exiting 0.

## Prepare the LineageOS 24.0 source build

Use a separate Linux checkout for LineageOS. The local manifest pins the published Android 17 device tree and vendor source. The vendor filesystem comes from the exact November 28 OTA through the extractor below. The extractor checks the OTA hash, the full block stream, the physical partition size, and the ext4 signature before saving the image. Keep the proprietary image local.

Run these commands from the root of an otherwise empty Android checkout. Set `port` to the absolute path of this project and `baseline_ota` to the saved SM-T510 ZIP. Install the LineageOS build dependencies, including `repo`, Git LFS, and `brotli`.

```sh
repo init -u https://github.com/LineageOS/android.git \
  -b 4843590fdd7a4eff6b0e97f68643cffce352b3dd --git-lfs --no-clone-bundle --depth=1
install -D -m 644 "$port/manifests/gta3xlwifi.xml" .repo/local_manifests/gta3xlwifi.xml
repo sync -c -j6 --fail-fast
python3 "$port/scripts/extract-baseline-vendor.py" "$baseline_ota" ../artifacts/vendor.img
bash "$port/scripts/build-mainline-system.sh" "$PWD" ../artifacts/vendor.img "$(command -v repo)"
```

The build wrapper saves the complete project revision list in `.repo/smt510-platform-pins.xml`, checks the verified vendor SHA-256, selects `lineage_gta3xlwifi_mainline aosp_current userdebug`, and builds System and Vendor. The mainline profile packages `/product` inside System to match the published Android 17 release. Its fstab omits the physical Product mount. The device identifier remains `gta3xlwifi`. The full source build and the standard networking path still need validation. The mainline profile excludes the recovery header writer and blocks the legacy boot and recovery packaging rule until the uniLoader ramdisk path is integrated. [Mainline integration](mainline-integration.md)

The baseline vendor reconstruction passed `e2fsck -fn`, with SHA-256 `2b0832168038a14028ecfb7486f1ecb4a5a1094bed911385ea9f8c525c8079b7`.

The initial Android configuration stopped at `VNDK version 30 not found`. The current [local manifest](../manifests/gta3xlwifi.xml) pins the same `prebuilts/vndk/v30` revision used by the published T510 Android 17 port. Keep this compatibility input with the Samsung vendor image and validate it in product configuration before building images.

The cgroup retest reached `linkerconfig`, which aborted because `/apex/com.android.vndk.v30` was absent. The pinned platform has the version 30 libraries but omits their APEX definition. The [VNDK 30 patch](../patches/android-mainline-vndk30-apex.patch) adds it using the same build defaults as the newer VNDK packages. Before flashing, inspect the final System image for the APEX under `system_ext/apex`, check its 32-bit and 64-bit libraries and versioned library lists, and repeat the strict policy, VINTF and guarded-boot input checks. The next on-device test must confirm that `apexd` activates it before `linkerconfig` and that Android advances past the prior linker abort.

After VNDK 30 was restored, Soong reported a visibility error in the legacy recovery-header helper. Soong validates its `libcrypto_static` dependency even when the selected product leaves the helper out. The build wrapper applies the [device port's package-scoped visibility change](../patches/boringssl-recovery-helper-visibility.patch) before generating the build graph. The mainline product still excludes the helper.

Soong graph generation made Ubuntu unresponsive with 23 GiB RAM visible to WSL and 6 GiB swap. With a 34 GB WSL memory cap and 16 GB swap, the next attempt again began swapping around 32 GiB resident. The current retry uses `JOBS=3 SOONG_INCREMENTAL_ANALYSIS=false SMT510_SOONG_GOMEMLIMIT=25GiB`. Soong launches its builder with a cleared environment, so the wrapper applies a host-tool patch to pass the optional Go heap target explicitly. The setting is a soft target. [WSL configuration](https://learn.microsoft.com/en-us/windows/wsl/wsl-config#configuration-settings-for-wslconfig)

The bounded retry completed Soong graph generation in 19m 22s. Kati then reported missing `libaudiohal@4.0` and five SELinux 30.0 mapping modules. The wrapper now verifies the published T510 patch hashes and applies the policy 30 reference data, mapping modules and their tests, the HIDL 4.0 audio client, and its corresponding Java version entry. The new build must still compile those modules and verify them against the exact vendor image. [Pinned T510 compatibility inputs](https://github.com/oddhap/android_build_samsung_gta3xlwifi/tree/4b950f67dec5f21fb3a9b2d75ae5e95d17be0bad/lineage-24.0/snapshots/port-20261118-29/patches)

The build cleared Make and reached 91% of the Android tasks before `aapt2` rejected the ARM64 WebView APK. The checkout contained a Git LFS pointer. The wrapper now verifies both ARM WebView APKs against the SHA-256 values from their pinned Git trees and pulls the LFS objects when necessary. Resume in the existing `out-smt510-mainline` directory to reuse compiled outputs.

The WebView retry produced System and Vendor images. A separate strict `secilc` compile against the actual Samsung Vendor policy found conflicting `iso9660` and `udf` labels. A dry run removing the conflicts also exposed permission assertions for health HAL BPF access, `llkd` app tracing, and the userdebug codec socket. The next System build uses the published T510 restrictions for those cases. Repeat the strict link against its finished System and exact Vendor before approving the guarded boot.

The rebuilt images passed the strict link. The host VINTF check then found that the generated framework matrix omitted SELinux compatibility version 30.0. Adding 30.0 to an extracted copy made the System and Vendor manifests pass. The [product-scoped build patch](../patches/android-mainline-vintf-policy30.patch) generates that declaration from source. Repeat the manifest and strict policy checks on the resulting image, then compare its boot-critical file hashes with the guarded ramdisk manifest.

Build the guarded 6.18 network diagnostic independently while Android sources sync. Use the same verified inputs as the diagnostic recipe above.

```sh
bash scripts/build-diagnostic.sh runs/network-preflight configs/android17-network-preflight.config
```

The clean networking preflight build passed the host packaging checks. Its diagnostic Boot image is 30,201,856 bytes with SHA-256 `05567c27ac6a8a177436d3ce2ca6c9cf5c86afdf6498e6e98bd532cb144da019`. This is the separate RAM diagnostic. The ROM's matched uniLoader Boot image still needs packaging and a tablet test.
