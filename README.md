# LineageOS Android 17 on the Samsung SM-T510

This project brings Linux 6.18 to the Galaxy Tab A 10.1 Wi-Fi (`gta3xlwifi`, Exynos 7904) and develops a matching LineageOS 24 device build. The long-term goal is a usable Android installation with validated CPU, GPU, thermal and battery controls.

The current Linux 6.18.66 diagnostic boots through Android second-stage init, opens a session with the tablet's Trustonic firmware, and activates 39 APEX packages. The installed ROM's legacy `netd1shot` check still triggers a shutdown before Zygote starts. The passing tests use a temporary RAM filesystem for `/data` and keep persistent userdata blocked.

- [Verified findings](docs/findings.md) records the hardware, Android and rollback results.
- [Roadmap](docs/roadmap.md) tracks the 6.18-specific LineageOS build and the checks still to run.
- [Diagnostic build](docs/build.md) documents the toolchain, pinned inputs and current build procedure.
- [Recovery](docs/recovery.md) describes the tested Boot-only rollback.

Target hardware is the SM-T510 Wi-Fi model. Only this model has been tested. The project currently produces diagnostic Boot images. A complete 6.18 LineageOS OTA has yet to be built or tested.

The Linux board patch carries the original kernel source terms, with GPL-2.0 included under `LICENSES/`. Source files with their own SPDX identifiers retain those terms. The repository's MIT license applies to its original documentation and other MIT-covered work.
