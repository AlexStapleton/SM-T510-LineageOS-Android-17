# Verified findings

## Guarded LineageOS 24 desktop, 15 December 2026

| Area | Observed result | Remaining question |
|---|---|---|
| Startup | The VNDK 30 System and 6.18.66 kernel reached setup and Home. One desktop run retained System Server PID 522 across 36 samples over 657 seconds including sleep. | Repeat with each candidate. The cached build lost USB at screen blanking after 129 seconds of post-unlock samples. |
| Graphics | Mali-G71 created an ES 3.2 context. The composer copies Android buffers into simpledrm. Caching reduced mean direct copy time from 30.28 to 2.60 ms across the initial comparison windows. | The operator still saw slow scrolling. Later samples averaged 25.12 ms between submissions including gaps. Physical refresh and input latency remain unmeasured. |
| Controls | Touch advanced setup, both volume keys moved the slider and touch returned after wake. | Blanking draws black pixels and leaves the backlight lit. |
| Storage and keys | Files displayed the test document on temporary storage. Software KeyMint supported the disposable boot. | The 507 MB free reading describes the test environment. Hardware key wrapping, persistent encryption and multi-image restore still need validation. |
| Battery and peripherals | Android reported 99% and 4.261 V. Wi-Fi found no networks. Bluetooth HCI and the camera provider failed. | Temperature, health, usable capacity, charger state and peripheral dependencies are open. |

The [engineering log](first-rom-boot.md) records separate runs and their limitations. The [roadmap](roadmap.md#current-priorities) defines the next checks.

These results are from one SM-T510 Wi-Fi tablet with Exynos 7904 and 3 GB fitted RAM. The 6.18 diagnostics expose about 1.85 GiB of usable RAM with the current conservative memory map. The Android baseline is the unofficial LineageOS 24 build `1795896794`, kernel `4.4.302-gefbdbfa3-dirty`, and TWRP `3.7.1_12`. [Exact baseline OTA](https://github.com/oddhap/android_build_samsung_gta3xlwifi/releases/tag/lineage-24.0-20261128-1795896794)

## Linux and power

| Area | Observed on hardware | Open work |
| --- | --- | --- |
| Boot | 6.15 and 6.18 reached a USB serial shell. The 6.18 probe passed a controlled cold boot and detected the 58.2 GiB eMMC. Read-only recovery samples matched the original. | Recover the remaining RAM bank after reservation and DMA checks. Investigate the alternate GPT warning before any partition work. |
| Boot layout | Moving uniLoader's Linux destination to `0x94000000` avoided the Samsung ECT reservation at `0x90000000`. The probe initramfs starts at `0x89000000`. Boot images fit the 32 MiB partition. | Preserve the verified address and size checks in subsequent packages. |
| Display and input | The 6.18 console worked through the bootloader framebuffer. GPIO Power-button wake was observed from suspend-to-idle; some trials needed a second press. | Native panel, touchscreen and backlight, repeatable first-press wake, pin-controller retention and deeper suspend. |
| Thermal and battery | Exynos temperature readings and the S2MU005 gauge worked in diagnostics. Gauge telemetry remained available after resume. | Validate throttling and battery energy per task. Sustained charging, power delivery and battery-life gain remain open. |
| Charger and USB-C | Cable detach produced a charger mode change even with the watchdog disabled. The two observed interrupt counters did not advance in that trial. | Confirm the hardware event source and input-current behavior before exposing charge controls. |
| CPU idle | This SoC has six Cortex-A53 cores and two Cortex-A73 cores. Per-core C2 entry and return were observed on both CPU types. The A73 result has limited repetitions. | Repeat per-core tests, then look for separate evidence of cluster power-down or system idle. |
| CPU and GPU tuning | The CPU and GPU frequency drivers and operating points still need board validation. | Verify ACPM communication, clocks, voltage tables, shared regulator constraints and thermal limits before making adjustable power profiles. |
| microSD | A portable-volume workaround was tested successfully on the existing Android 17 build. | Revalidate mount, read, write, eject and reboot under 6.18. |

The 6.18 prototype uses upstream Linux 6.18.66 with board changes. Google's `android17-6.18` is a separate Android Common Kernel and a reference for Android-facing features. [Android Common Kernel compatibility](https://source.android.com/docs/core/architecture/kernel/android-common#compatibility-matrix)

## Earlier Android startup on the original System image

| Milestone | Result |
| --- | --- |
| System and vendor | Both installed ext4 filesystems mounted read-only without journal replay. The installed init and linker were confirmed. |
| SELinux and init | Native Android first-stage and second-stage init ran. The installed policy loaded, and second-stage init entered `u:r:init:s0` in enforcing mode. |
| APEX namespaces | A `chroot()`-only diagnostic lost the Android root on `setns()`. Making Android the mount namespace root fixed it. |
| Early services | Built-in Binder and legacy cpusets let service managers and `vold` start. Both ARM32 and ARM64 BoringSSL self-tests passed. |
| Trustonic | The port registered `/dev/mobicore` and `/dev/mobicore-user`. The vendor daemon completed ioctls with existing secure firmware. Keymaster completed initial configuration and shared HMAC operations. A later secure key-wrap and key-generation attempt was rejected. The legacy IRQ trigger flag produced a kernel warning. |
| Storage setup | Android reached `post-fs-data` with temporary `/data` and confirmed `EPERM` for physical userdata. Temporary copies of the vendor init inputs removed waits for blocked physical partitions. Persistent Samsung `fileencryption=ice` remains unverified. |
| Full APEX activation | Five bootstrap packages activated. Later, the full activation pass reported 39 packages after raising the RAM filesystem ceiling to 640 MiB and allowing read-only loop-backed dm-verity mappings. The 27 compressed APEX inputs expand to 377 MiB. |
| Networking | `netd1shot` exited with status 1 and initiated shutdown. A follow-up built IPv6 and the legacy IPv4 and IPv6 firewall tables into the kernel. Both restore processes appeared, and the one-shot still failed. The specific check remains unidentified. |
| Framework and UI | This earlier experiment stopped before Zygote. The rebuilt System reached the desktop. |

The original Samsung Trustonic source was taken from the release's pinned commit, `efbdbfa3e216b0c300d381c340b0a22b24e15c13`. The imported files were checked against their Git blob IDs. The driver port retains the existing device ABI and secure firmware. [Release source lock](https://raw.githubusercontent.com/oddhap/android_build_samsung_gta3xlwifi/e776759/sources.lock.json) · [Pinned Exynos driver](https://github.com/oddhap/android_kernel_samsung_gta3xlwifi/tree/efbdbfa3e216b0c300d381c340b0a22b24e15c13/drivers/gud/gud-exynos7885/MobiCoreDriver)

The tested firewall diagnostic was 30,070,784 bytes. Team Win verified SHA-256 `d16cbae454ce2c430f8042c6a931b1f243379295d0a0d6ee8f0e9d2255dc3789` on Boot. The repeatable pass markers were Trustonic ready, persistent userdata denied and 39 APEX packages activated. The immediate failure marker was `reboot,netd1shot-fail`. The verified original 4.4 Boot image has previously been restored and Android reported `sys.boot_completed=1`.
