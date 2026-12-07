# Build and test roadmap

## Pair LineageOS with the 6.18 kernel

See the [mainline integration comparison](mainline-integration.md) for the source pins, the tested networking config fragment, and the first combined runtime test.

- [ ] Create a separate `gta3xlwifi` device build profile for the 6.18 kernel and keep the original 4.4 release as the comparison baseline.
- [ ] Compare the 6.18 kernel with Android 17's standard networking requirements. Confirm the BPF loader and the netfilter, cgroup, routing and per-UID accounting interfaces before selecting the standard Android networking path. Keep the old ROM's fail-closed check in place while diagnosing it.
- [ ] Capture the first failing legacy `netd1shot` check and the IPv4 and IPv6 restore status. Test the diagnostic's read-only `/cache` effect on `/cache/gta3xlwifi_metadata` in the same boot.
- [ ] Verify Zygote, System Server and `sys.boot_completed=1` in one uninterrupted trace. Check firewall behavior and per-app byte accounting on IPv4 and IPv6 before calling networking usable.

## Validate the board interfaces

- [ ] Verify Keymaster registration, key generation and storage encryption. Start with disposable storage and keep existing userdata blocked during bring-up. Check Direct Boot, unlock and reboot before adopting a storage layout for the device build.
- [ ] Verify native display, touch, backlight, GPU, Wi-Fi, Bluetooth, audio, media, camera, sensors, portable microSD and USB functions separately. Confirm whether the installed HALs need ION compatibility, DMA-BUF heaps or rebuilt vendor modules.
- [ ] Check Trustonic interrupt trigger flags, `/dev/watchdog` registration, temperature reporting and charger control. Validate USB and Power-button wake and separate suspend-to-idle from deeper platform sleep.

## Measure battery and performance

- [ ] Establish actual CPUFreq and GPU devfreq operating points with the board's clock, regulator and thermal limits. Check the shared A53 rail under mixed loads and measure where CPUIdle is actually entering deeper states.
- [ ] Compare Balanced, Battery Saver and Performance using short repeatable workloads. Measure energy per task, thermals, frame drops and input latency. Expose controls only after those measurements establish their effects.
- [ ] Re-run the verified recovery procedure before distributing a new image. Save a build ID, input pins, image hash, and serial milestones for each tablet trial.
