# Recovery and rollback

The diagnostic images write the Boot partition only. On the tested SM-T510, TWRP identifies Boot as `/dev/block/mmcblk0p15`, with exactly 33,554,432 bytes. Confirm the model, recovery version, partition path and capacity on the actual tablet before any write. Use the recovery script with an explicit ADB device, expected current image digest and candidate image digest.

Keep a full Boot backup made before flashing, along with the matching LineageOS release and recovery files. The original working Boot snapshot was restored through TWRP, verified against its full SHA-256, and confirmed by `sys.boot_completed=1` on the original kernel. The snapshot belongs to the test unit and stays local. [Matching LineageOS release](https://github.com/oddhap/android_build_samsung_gta3xlwifi/releases/tag/lineage-24.0-20261128-1795896794)

If a probe leaves the tablet at its Linux console, the tested way back to TWRP is to hold **Power + Volume Down** until the screen goes dark. Keep holding Power and switch to **Volume Up**. At the Samsung logo, release Power and keep holding Volume Up until Team Win appears. Verify TWRP over USB before restoring. Do not use a Boot-only snapshot as a rollback for a later change to system, vendor or storage layout.
