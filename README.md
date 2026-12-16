# LineageOS Android 17 on the Samsung SM-T510

This project brings Linux 6.18 to the Galaxy Tab A 10.1 Wi-Fi (`gta3xlwifi`, Exynos 7904) and develops a matching LineageOS 24 device build. The long-term goal is a usable Android installation with validated CPU, GPU, thermal and battery controls.

**15 December 2026.** LineageOS 24.0 reaches the desktop on Linux 6.18.66. Setup, touch, volume buttons and a temporary file in Downloads worked on the SM-T510. One guarded desktop run passed a ten-minute sampled System Server check including sleep.

This is a development build. The test uses RAM-backed data and metadata, a disposable persistent-data test block and software KeyMint. Test files disappear on reboot. Physical userdata stays blocked. Keep the matching recovery images available.

**Open issues.** Scrolling is slow, the backlight stays on when the screen blanks, Wi-Fi finds no networks, Bluetooth and camera startup fail, and battery telemetry is incomplete. DRM fences signaled on the tablet. Startup submissions slowed to about 30 per second on the atomic build. See the [test log](docs/first-rom-boot.md#desktop-results) and [priorities](docs/roadmap.md#current-priorities).

- [Verified findings](docs/findings.md) records the hardware, Android and rollback results.
- [Roadmap](docs/roadmap.md) tracks the 6.18-specific LineageOS build and the checks still to run.
- [Build guide](docs/build.md) documents the diagnostic and the pinned LineageOS 24.0 source build.
- [Combined boot test](docs/mainline-integration.md#first-combined-runtime-test) defines the host, Android startup, networking and hardware checks.
- [Recovery](docs/recovery.md) covers the demonstrated Boot-only rollback and the planned multi-image restore checks.

Target hardware is the SM-T510 Wi-Fi model. Only this model has been tested. The project currently produces diagnostic Boot images. A complete 6.18 LineageOS OTA has yet to be built or tested.

The Linux board patch carries the original kernel source terms, with GPL-2.0 included under `LICENSES/`. Source files with their own SPDX identifiers retain those terms. The repository's MIT license applies to its original documentation and other MIT-covered work.
