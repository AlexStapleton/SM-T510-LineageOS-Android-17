# First guarded LineageOS 24.0 boot on the SM-T510

The pass condition is Android 17 reaching `sys.boot_completed=1` on Linux 6.18.66 with SELinux enforcing and `/data` in RAM. Use the `lineage_gta3xlwifi_mainline` build, the verified Samsung vendor image, and the tablet's existing physical partition layout. [Build guide](build.md) · [Integration checks](mainline-integration.md)

## 1. Prepare the image set on the laptop

- [ ] Confirm the build wrapper exited successfully. Record the build ID, pinned project revisions and patch hashes. Verify the finished System and Vendor files before packaging Boot.
- [ ] Inspect System for `/init` pointing to `/system/bin/gta3xlwifi_first_stage_init`, the separate `/system/bin/init` executable, and `/product` resolving inside System. Check the selected fstab, APEX inventory, both userspace ABIs, and the standard BPF and `netd` configuration.
- [ ] Check the built framework compatibility matrices against the exact Vendor manifests. Verify the Android 11 SELinux compatibility files and HIDL audio client are present. Record the policy build and vendor compatibility results.
- [ ] Package Linux 6.18.66, the T510 device tree and the guarded RAM disk with uniLoader. Match the guard's expected init and fstab to the built System. Verify the Boot header and payload, kernel and RAM disk placement, enforcement settings and storage guard. Keep a serial capture path that works before Android ADB starts.
- [ ] Verify the packaged hashes of both init stages, root fstab and `netd.rc` against the final System image. The guarded ramdisk checks those hashes and stages read-only RAM copies of both fstabs before launching Android.
- [ ] For the cgroup retest, verify the packaged hash of `cgroups_28.json`. The guard marks its `schedtune` entry optional on a labeled RAM copy. The shipping API level, cgroup v2 descriptor and compiled System image stay the same.
- [ ] Make an image manifest with SHA-256 values, stored sizes and expanded sizes. Prepare raw readback comparisons for the exact ranges the installer writes. Check the expected partition limits against the [board build](build.md), then confirm the actual sizes in Team Win.

## 2. Preflight and write from Team Win

- [ ] Confirm the SM-T510 ID, USB device, TWRP version, partition names, byte capacities and mount status. Capture the current Boot hash and fingerprint the current System and Vendor contents. Keep the November 28 fallback and the working Boot backup on the laptop.
- [ ] Verify the baseline OTA's hash and TWRP identity check, or verify raw restore images for every partition in the write set. The planned set is Boot, System and Vendor. Skip a Vendor write if a full hash comparison proves it already matches. Product content lives in System. [Recovery](recovery.md)
- [ ] Stage and write the required System and Vendor payloads, then Boot. Verify the digest of each written range before rebooting. If a write or readback fails, stay in Team Win and restore any partition already changed.

The connected tablet's System backup matched a full live SHA-256, and its Vendor hash matched the candidate exactly. The recovery transfer check exercised a verified offset write in `/tmp`. Use `ram-probe/write-system.ps1` to stage and hash each chunk because recovery `/tmp` is smaller than the System image.

## 3. Run one guarded Android boot

Start serial capture before rebooting. The matched-ROM guard allows up to three minutes for Android startup after launching first-stage init. Record the first timestamp for every checkpoint. Add `logcat`, service status and mount information if ADB appears. Keep each result as pass, fail or unobserved.

For the Trustonic-enabled kernel, run [the serial collector](../ram-probe/collect-serial.ps1) with `-AndroidServices -TrustonicProbe`. This binds the TEE after checking that physical userdata is read-only and before Android loads SELinux. For a Mali candidate, run the separate `-KbaseProbe` inventory at the RAM-probe shell first. It captures the device node, deferred suppliers, G3D clocks and kernel probe messages.

| Checkpoint | Evidence |
|---|---|
| Loader and kernel | uniLoader handoff and Linux 6.18.66 release |
| Storage guard | Read-only System and Vendor, RAM-backed `/data`, physical userdata denied |
| Android init | Expected build ID, policy load, SELinux enforcing, and real second-stage init |
| Early services | Trustonic startup and actual APEX activation count against the built inventory |
| Networking | BPF filesystem and cgroup setup, program attaches and pinned maps, then `netd`. If `netd1shot` runs, record its exit status and first failing check. |
| Framework | Zygote, System Server and `sys.boot_completed=1` |

If the storage guard fails or Android enters a reboot loop, return to Team Win. If startup stalls, save the last successful checkpoint and the first failing log line. On a successful framework boot, use the same session for IPv4 and IPv6 connectivity and per-app accounting if a test interface is available. Record those separately from the boot result.

### Disposable KeyMint comparison

Use the AOSP C++ software reference as a diagnostic for the fresh-user LockSettings failure. Build only `android.hardware.security.keymint-service`. The [staging script](../ram-probe/stage-software-keymint.py) collects its vendor ELF dependencies. The [packaging script](../ram-probe/package-software-keymint.sh) overlays the HAL, its declarations and the policy additions from the ramdisk. The policy must pass compilation with neverallow checking. The same installed System and Vendor images, enforcing SELinux, RAM-backed data and persistent test block, and read-only RPMB filter apply.

Record whether the service stays running, LockSettings creates the first protector, System Server keeps running, and `sys.boot_completed` is set. A successful run would isolate the hardware-backed Keymaster path for this boot failure. Production use still requires a hardware-backed Keystore and a separate encrypted-storage qualification.

### Display and System Server stall

Use the guarded DRM comparison to check physical scanout. A visible pattern from an Android-allocated buffer verifies the display path used by that probe. To verify the Android UI, record the test activity resuming, receiving focus, drawing its labeled yellow-and-cyan surface, and changing colors after a tap.

Run the observer asynchronously at boot completion. Launch the temporary app when Android user 0 credential-encrypted storage is available and ActivityManager reports `RUNNING_UNLOCKED`. Compare the boot, storage-ready, activity lifecycle, SurfaceFlinger layer and watchdog timestamps from the same serial log.

Android creates its ANR stack files with mode `0600`. The owner-mode observer uses the file owner's system UID with the existing shell SELinux domain. It reads selected System Server threads from RAM-backed `/data/anr` and sends bounded excerpts over USB. The app launcher retains its shell UID. Keep SELinux enforcing and record the user state even when no readable stack is available.

The matched System image sets `ro.dalvik.vm.enable_uffd_gc=true`. The previous kernel has `CONFIG_USERFAULTFD` disabled, and both Zygotes log an ART boot-image read-barrier mismatch. For the kernel-only comparison, build `CONFIG_USERFAULTFD=y` and reuse the exact guarded ramdisk. Check boot-image acceptance in both Zygotes, time to boot completion and user unlock, the saved ANRs and app draw. The Android runtime requests `UFFD_USER_MODE_ONLY`. Keep the kernel default for unprivileged kernel-mode faults.

The userfaultfd comparison eliminated the logged read-barrier mismatch and reduced the dex optimization phase from 53.2 to 9.3 seconds. System Server still stalled. Its main and display threads waited on the ActivityManagerService monitor while the holder waited for a connection to the low-memory killer daemon. The daemon requires PSI memory-pressure monitoring and repeatedly exited on the guarded kernel with PSI disabled. Enable PSI in the next guarded comparison and check the daemon connection and System Server before diagnosing the remaining display focus issue.

### Next test and pass criteria

1. Keep userfaultfd enabled and add built-in PSI with the same System, Vendor, and storage guard. Use one guarded boot to check `/proc/pressure/memory`, stable `lmkd` operation and a successful framework connection. Track the same System Server PID across boot completion, user unlock and ten minutes after unlock. If it stalls or restarts, capture the first fatal event and the lock holder before choosing another change.
2. In that boot, collect Bluetooth and composer errors alongside the temporary activity's resume, focus and draw status. Record the native display path separately from the diagnostic DRM preview. The preview can put a test frame on the panel, while Samsung's composer still gets `ENOTTY` from its legacy presentation ioctl. If the framework stays healthy and normal presentation still fails, compare implementing the required vendor display ABI with integrating a DRM-backed composer before the next hardware run.
3. Once the framework and native presentation pass, verify on-panel app draw and a tap that changes the app's colors in a single hands-on session. Qualify persistent encrypted storage and hardware-backed KeyMint separately before calling the ROM daily-use ready. Use short repeatable workloads to measure CPU frequency and idle residency, suspend and battery drain before tuning defaults.

The PSI comparison passed the framework check. The same System Server PID answered all 40 checks through 600 seconds after unlock while `lmkd` stayed running. The test app rendered in Android, and the native composer still failed its framebuffer presentation ioctl with `ENOTTY`. Bluetooth aborted after its HIDL HAL could not open `/dev/scsc_h4_0`. The next hardware test should check native composer presentation, Bluetooth error-dialog focus and physical touch using this stable framework baseline.

### Native simpledrm presentation trial

The Samsung composer submits `S3CFB_WIN_CONFIG` to fb0. simpledrm exposes a DRM/KMS interface and returns `ENOTTY` for this Samsung-specific command. The [guarded composer](../ram-probe/drm-composer.c) uses Android's HWC2OnFbAdapter for client composition. The 32-bit HAL waits on the client target fence, queries the Samsung gralloc stride, locks the buffer for CPU reading, converts RGBA to XRGB and submits one of two simpledrm buffers. This fixed-mode diagnostic uses software vsync and full-frame copies. It requires a separate performance and battery evaluation before use as a daily driver.

The package uses the verified PSI kernel, overlays the vendor composer module from the read-only RAM image, and removes the trigger for the standalone preview. Check for `T510DRM` initialization and increasing presentation counts, then verify the UI appears and responds to a tap. A Bluetooth dialog can still take focus. Record its presence separately. The previous PSI Boot image removes this overlay on rollback.

### Composer bring-up on the PSI kernel

The initial `kbase-guarded-drm-composer` run exited with status 1 before registration. In `kbase-guarded-drm-composer-trace` a filtered logcat reader captured `open composer`, then `required gralloc callbacks missing`. Android loaded the HAL. Its combined callback check failed before opening card0, so this run gives no evidence about DRM presentation. The check did not distinguish which callback was missing.

The exports retry opens the 32-bit vendor gralloc library directly and resolves HMI, stride, lock and unlock individually. All four names were verified against its dynamic symbol table. These private symbols are specific to this Vendor image. Check initialization, successful presentations, panel contents and touch separately. The CPU copy remains a diagnostic path with unmeasured power cost.

The exports retry logged both `resolved Samsung gralloc exports` and `HWC2 simpledrm initialized` before service exit 1. The stock 2.1 service contains the reliable-fence check. AOSP HwcLoader requires reliable present fences for native HWC2 modules, while HWC2OnFbAdapter advertises `PresentFenceIsNotReliable`. This was inferred from source and the service binary. The initial log filter missed that error string.

The synchronous diagnostic suppresses that flag and returns -1 after the blocking copy and SETCRTC. This allows client buffer reuse once the copy finishes. It does not measure physical scanout completion. Revisit timestamps and synchronization before production use.

### First visible Android setup and verified touch

Run `kbase-guarded-drm-composer-sync`, Boot SHA-256 `1c850d353ff5ac55c64af333a06b900cb505ef7997825bf1984595056eefa22b`. The kernel and compiled SELinux policy matched the PSI baseline. Only Boot was written. The RAM-backed test block and storage guards stayed in place. The screencap preview was inactive.

* Composer PID 264 initialized. Frame 1 reached DRM at 45.73 seconds and frame 300 at 94.93 seconds, about 6.1 submissions per second during startup. Android reported boot complete at 110.30 seconds. User 0 was unlocked at the 118-second sample.
* The operator saw the LineageOS Welcome screen and a Bluetooth crash dialog, dismissed the dialog and tapped Start. Setup advanced to the next page. This verifies visible Android composition and a real tap. It does not qualify multitouch, screen blanking or resume.
* The 2.1 service stayed up past registration after the capability change. SurfaceFlinger logged invalid present fences. The repeated message exhausted the UI trace quota. A subsequent source change excludes duplicates from the shell relay, leaving the original SurfaceFlinger errors visible. Do not infer the test APK was visible.
* Bluetooth failed in HIDL HCI initialization and the camera provider crashed. Neither is fixed by presentation. Next measure lock, conversion and SETCRTC time separately, verify the supported plane formats, and test synchronized presentation before treating this as a battery or performance baseline.

The on-device monitor reported PASS at 612 seconds after unlock, 26 samples, activity PID 523, user unlocked and lmkd running. Elapsed time included sleep. USB capture has gaps. Preserve both `trustonic/probe-serial.log` and `trustonic/resumed.log`. The last visible frame appeared frozen until a short Power press restored touch. The kernel reported suspend exit at 653.11 seconds of uptime. The adapter's setPowerModeHook returns success without blanking the display. Actual backlight power remains unmeasured. Implement and verify panel blanking and restoration separately from frame throughput.

The unflashed `kbase-guarded-drm-composer-timing` image records 30-frame average microseconds for time between posts, lock, conversion, unlock and blocking SETCRTC, plus peak post duration. Time between posts includes inactivity, rendering and fence waits. Compare continuously animated intervals only.

The operator completed Setup and reached the LineageOS desktop, with low storage and a question mark on the battery icon. Full APEX runs use a 640 MiB tmpfs for /data. Space remaining at the warning was not measured. At 27.986880 seconds healthd reported no battery devices. The kernel includes CONFIG_BATTERY_S2MU005_FG and enables the 0x3b gauge node. The driver offers voltage, current and capacity but lacks present and status. Compare sysfs visibility with dumpsys battery before changing the HAL or driver. Do not infer charge state from the icon.

Desktop observations and follow-up checks

* Files showed no files. Persistent userdata was denied by design. CONFIG_FUSE_FS=m and first-stage init skipped /lib/modules. Check /dev/fuse and emulated storage mount state separately from the empty RAM volume. Test with a disposable file on temporary storage only.
* Neither volume key worked. The running DT contains only Power under gpio-keys. The pmaports T510 reference at 5e2d072 uses active-low gpa1 pins 5 and 6 for Volume Up and Down. Verify pin mux and both press/release pairs before testing audio.
* Camera failed. The two captured log segments include 86 Samsung provider SIGSEGV exits. The first trace faults at address 0x8 in CameraModule::notifyDeviceStateChange+6. Determine why provider initialization did not yield a usable camera module before attempting an app fix.
* The unflashed timing-gauge diagnostic adds read-only storage, sysfs and dumpsys battery samples. Its Boot SHA-256 is `0361a287b6075095ae8343fee37a213f0c75c1f94eb2831e3f9ddc202964f31d`.

### Guarded desktop bundle

Run `kbase-guarded-drm-desktop` uses kernel output `kbase-guarded-desktop-kernel`. The staged kernel config differs from PSI only in FUSE_FS=m becoming y. The desktop patch adds GPIO keys 115 and 114 and exposes the read-only gauge as battery. Presence uses a successful positive voltage reading and status uses signed net current. Neither establishes USB cable state. The test policy labels the gauge power supply path sysfs_battery.

Boot SHA-256 `32fc28459e918d27dabb9dfead18da884c4c5b50b956dbe8f764e49160f708f9`. The RAM data ceiling increases to 896 MiB. Only temporary Downloads is eligible for a test file after checking the FUSE mount. Confirm physical userdata and persistent block denials, temporary data capacity, mounted storage and file readback separately. The compositor tests NEON channel conversion, timing and a black frame on screen-off. Black pixels do not establish backlight shutdown. Check both volume keys and return of touch after wake on the panel.

#### Desktop results

System Server stability passed across 657 elapsed seconds after unlock, including sleep. All 36 on-device samples reported activity PID 522, user 0 unlocked and lmkd running. The second screen-off and wake were logged at 672.39 and 780.47 seconds. This is a sampled stability check, not continuous active use.

Team Win verified the previous Boot, System payload and Vendor hashes before the Boot-only write. Readback matched all 33,202,176 bytes. The serial guard confirmed denial of physical userdata and persistent access. Boot completed at 115 seconds. User 0 unlocked by 123 seconds. Logs are split across `trustonic/probe-serial.log` and `trustonic/resumed.log`.

* Both volume buttons moved the slider. The temporary Downloads file passed write/read at 305 seconds and was visible in Files. FUSE reported 495,260 KiB free at that check. Settings reported 87% used and 507 MB free. Its usage percentage does not match tmpfs accounting and says nothing reliable about physical userdata.
* The operator confirmed black pixels on Power, a lit backlight and touch after wake. The composer reported success switching off at 403.95 seconds and on at 418.69 seconds. Real panel and backlight power control remains open.
* The first 300 frames spanned 47.13 seconds, about 6.3 submissions/s. The copy and channel conversion cost about 140 ms per frame against 6 ms for the DRM commit. Test direct import or GPU conversion next. Keep the current path as a reference.
* Android reported 99%, present and 4.261 V. USB power detection, health, pack temperature, design and maximum capacity are unresolved. Zero temperature is a missing reading. The diagnostic shell was denied sysfs reads while healthd could read the gauge.
* Wi-Fi found no networks. CFG80211 and MAC80211 are modules and first-stage module loading was skipped. No board WLAN support was identified in the running DT. Verify Samsung connectivity dependencies before attributing a single cause. Bluetooth HCI initialization and the camera provider still fail.

### Desktop follow-up plan, 15 December

Hardware references below use Samsung kernel revision `00e4b9481434f9b0b644925a9bb2feaf3940219d` in the local kbase-port/upstream checkout. The board files live under arch/arm64/boot/dts/exynos/dtbo. No follow-up image has been flashed.

1. **Pack telemetry.** Apply [the telemetry patch](../patches/linux-6.18-t510-pack-telemetry.patch) after the desktop patch. The staged gauge object compiled and [the conversion test](../ram-probe/check-t510-pack.sh) checked channel 1, all 4096 input codes and the 41-point GTA3XL table. Raw 2077 returned 24.5 °C. Check temperature against an independent reading before and after suspend. Verify that Android consumes the sysfs attributes. The 6000000 µAh design estimate comes from Samsung's configured 6000 mAh full capacity. Confirm the installed pack specification. Do not use this constant as learned maximum capacity or infer wear. Leave health unknown until real fault and pack data are available. Add read-only charger input reporting from the previously observed S2MU005 STATUS0 and INPUT_STATUS transitions, then compare with actual cable state. No charger writes.
2. **Frame timing.** Build with SMT510_COPY_COMPARE=1 to alternate direct and 16-row staged copies for the first 300 submissions. Both HAL variants compiled. Compare the per-stage read, swizzle and write measurements, then verify color order and frame integrity. If reads dominate, test CPU-readable cached client targets with explicit synchronization. If writes dominate, target compatible DMA-BUF import. Validate format, stride, modifier, fences and ownership before direct presentation. RGBA and XRGB byte order differ. A blind import can swap colors.
3. **Real blanking.** Samsung's hx8279d_gta3xllte_lcd_ctrl.c uses a DSI page selection and brightness command 0xB8. display-lcd_gta3xl_common.dtsi identifies panel supply and reset GPIOs. Those pins are not brightness controls. Verify the physical panel revision and DSIM host clocks and handoff before introducing a panel backlight device. Compare dim, off and restore against actual light and battery current. Keep the loader framebuffer as fallback.
4. **Wireless.** exynos7885-gta3xlwifi_defconfig enables SCSC_CORE, SCSC_PLATFORM, SCSC_WLBTD, SCSC_BT and SCSC_WLAN. exynos7885.dts defines samsung,scsc_wifibt with two mailbox regions and MBOX, ALIVE and WDOG interrupts. Verify firmware, board calibration and reserved memory before starting this shared core. Then validate wlan0 scan and the Bluetooth HCI transport separately. Built-in cfg80211 alone cannot provide the radio.
5. **Camera.** exynos7904-gta3xl_camera.dtsi identifies rear 4HA and front 5E9. Capture the first camera module load error before notifyDeviceStateChange. Inventory FIMC-IS, CSI, sensor clocks, regulators, firmware, IOMMU and video nodes before selecting a HAL path. A null check alone cannot bring up either sensor.
6. **Storage.** Retain RAM data for all of the above. Qualify persistent encrypted storage separately. Never use the Settings percentage from this guarded boot to size or repair physical partitions.

### Display copy comparison, one guarded boot

Run `kbase-guarded-copy-compare`, Boot SHA-256 `1a7a98cdb6a990787739bcb4dd194ced17b078c87c99e18c236c08efa577625a`. The original System and Vendor hashes matched. Kernel, base DT, config, composer service definition and compiled SELinux policy matched the desktop build. Only Boot changed. The serial guard verified RAM-backed data, read-only System and denied access to physical userdata and the persistent block. Android completed boot at 111.99 s. The operator saw normal colors and slow animation.

The [analyzer](../ram-probe/analyze-copy.py) extracts only composer log lines to exclude relayed duplicates. Each method ran for five alternating windows of 30 submissions. Direct means the previous CPU conversion loop, not hardware scanout. Staged means copying 16 rows at a time into scratch RAM, swapping red and blue there, then copying them to DRM. The first 300 frames took 47.08 seconds from first to last submission, about 6.35 submissions/s. The diagnostic returned to direct conversion after frame 300.

| Measurement | Mean of window means | Median of window means |
|---|---:|---:|
| Direct copy | 129.49 ms | 139.16 ms |
| Staged copy | 152.82 ms | 152.74 ms |
| Staged source read into scratch | 144.02 ms | 144.08 ms |
| Staged channel conversion | 5.35 ms | 5.44 ms |
| Staged output write | 3.28 ms | 3.32 ms |
| Staged DRM commit | 6.05 ms | 6.07 ms |

The first direct window was unusually fast at 87.63 ms. Every staged window was slower than its preceding direct window. The source-to-scratch step took 94.2% of staged copy time. The timing isolates the expensive operation, but does not prove the source cache policy. The installed FramebufferSurface requests HW_FB, HW_RENDER and HW_COMPOSER. The diagnostic ION port uses write-combined mappings for uncached requests. Verify the actual client target allocation flags and mapping before changing them. Compare a CPU-readable cached allocation specifically for client targets with explicit GPU/CPU synchronization. Check for stale pixels and color errors under motion. Avoid a global cache change. Longer term, evaluate compatible GPU conversion or scanout without CPU reads.

### Display cache trace

Run `kbase-guarded-display-cache` reached boot completion at 116.91 seconds and unlocked user 0. The kernel trace records allocation flags, mmap cache mode and CPU synchronization for a bounded number of full-frame-size buffers. The size filter only controls logging. The optional RAM libui overlay requests CPU read access at allocation time. It preserves the existing legacy mapper and retries with the original flags on allocation failure.

The initial exact-name filter did not match. The composer identified inodes 16, 27 and 29 with stride 1200 and producer and consumer usage 0x1b00. Each matched a 9,220,096-byte ION allocation with flags 0x40 and wc=1 on both mappings. The earlier 0x1a00 allocations were different buffers. Although the first 300 submissions averaged 24.7/s, the direct copy at frame 900 averaged 141.85 ms again. Do not attribute this transient improvement to caching. The corrected filter requires surfaceflinger, a single unprotected RGBA8888 layer, 1200×1920 and exact usage 0x1b00. Verify selection 0x1b03, client inode correlation, wc=0, begin/end CPU access, sustained copy time and visible motion before accepting it.

### Corrected cache selection, 15 December

Run `kbase-guarded-display-cache-usage`, Boot SHA-256 `7b3c50cf1d9cfb59de5b9d5fc6ecf08149631551df41acd9afd09469da666198`. Recovery verified the incoming Boot, System payload and Vendor hashes. Only Boot was written and all 33,204,224 bytes passed readback. The runtime guard confirmed RAM data and metadata, read-only System, denied physical persistent access and denied userdata. Android completed boot at 104.32 s and user 0 was unlocked at 108 s.

The actual name is LegacyFramebufferSurface. The corrected allocation filter left 0x1a00 unchanged and selected 0x1b03 for all three 0x1b00 requests. Samsung returned producer and consumer usage 0x1b06. Each of inodes 14, 27 and 29 had ION flags 0x63 and wc=0 for both SurfaceFlinger and composer. Bounded tracing captured 16 matched CPU access pairs (6, 5 and 5 respectively). The observed name could further narrow the filter in a future build.

| Startup measurement | Original copy comparison | Uncached trace | Cached retry |
|---|---:|---:|---:|
| First 300 submissions per second | 6.35 | 24.7 | 47.7 |
| Mean direct copy, ms | 129.49 | 30.28 | 2.60 |
| Mean staged source read, ms | 144.02 | 21.44 | 2.34 |
| Direct copy window ending at frame 900, ms | — | 141.85 | 5.54 |

Between submissions 300 and 2400 the compositor averaged 43.55 submissions/s. Timed copy windows from 900 through 3300 stayed below 6.3 ms. The direct path is preferable after the A/B measurement. Invalid present fence warnings remain. These are submission rates during startup, not panel refresh measurements or sustained UI benchmarks. Keep the cached mapping and CPU synchronization together. Check motion, sleep/wake and sustained load before making the change permanent.

The tester still reported slow motion. Six 30-frame samples ending at frames 2700 through 4200 after unlock averaged 5.55 ms conversion, 5.97 ms SETCRTC and 2.26 ms combined mapping and release. The resulting 13.78 ms post plus 11.34 ms between posts exceeds the 16.67 ms budget for 60 Hz. The run's direct-windows.csv contains these samples. Gaps include idle time, so they cannot isolate app rendering or vsync delay. No visual correctness verdict was supplied for this boot.

System Server retained PID 523 through sample 9 at 129 s after unlock with lmkd running. USB serial disconnected at screen blanking around uptime 242 s. The initial log does not establish a ten-minute pass.

Next measure a repeatable scrolling workload with timestamps for input, SurfaceFlinger scheduling, acquire completion, post and DRM return. Separate idle periods. Compare against direct cached conversion alone and investigate the missing present fence before claiming a panel rate.

### Atomic presentation candidate, 15 December

Run `kbase-guarded-display-fence`, Boot SHA-256 `dbf123337204b19ba63f33594249b357a3de683f57b7633cef22f0698e4c13e7`. Tested on the SM-T510. Set `SMT510_ATOMIC=1` alongside the cached usage build flags. Stage the previous drm-buffer and ui-probe.apk in the new run directory first. The kernel, compiled policy digest and extracted guard files match the previous build. Only hwcomposer.exynos7904.so changed in the extracted file comparison. Extraction did not reproduce file ownership on the host.

The adapter previously returned -1 on every successful post. The new path sets up geometry once, submits FB_ID and CRTC OUT_FENCE_PTR together, and passes a duplicate of the resulting sync_file to Android. The composer waits for its own descriptor before reusing either scratch buffer or blanking. EBUSY retries synchronously. The alternating conversion benchmark is disabled. The lock column now includes waiting for the last commit and commit time measures submission. Compare elapsed time between equal frame counts as well as stage timings.

Linux 6.18.66 drm_atomic_helper_commit_tail calls drm_atomic_helper_fake_vblank after plane updates. Simpledrm has no physical vblank feedback here. This fence can report framebuffer completion only. The adapter still synthesizes a 60 Hz callback.

#### Atomic display results

After a USB interruption, recovery repeated the complete preflight. Incoming Boot, System payload and Vendor matched. Only Boot changed and all 33,204,224 bytes matched on readback. Android selected the fresh 1 MiB loop7 RAM block. The log confirmed read-only root and System, RAM-backed data and metadata, and denied physical persistent and userdata access. Boot completed around 108 seconds and user 0 was unlocked at 111 seconds.

* Composer PID 587 reported a single signaled fence at frames 1, 2, 3, 600, 1200, 1800, 2400 and 3000. No invalid present fence warnings were captured before sleep, compared with 47 in the previous trace. Service logging is bounded. No timeout or composer restart was observed.
* The first 299 intervals took 10.014 seconds (29.86 submissions/s versus 47.7 previously). Four 30-frame samples ending at frames 600 through 1500 averaged 8.11 ms inside post including 5.37 ms conversion and 0.46 ms submission, followed by a mean gap of 25.13 ms. The async ioctl returns before the kernel finishes the copy. The previous run also alternated conversion methods for the first 300 frames. Neither run measured physical refresh or touch latency.
* The 33 ms cadence is close to two nominal 60 Hz periods. Check whether SurfaceFlinger reschedules while a previous frame is pending. Compare a fixed scrolling workload with and without using the simpledrm completion timestamp for vsync prediction. Preserve actual fence waits and change one timing input at a time.
* System Server PID 527, lmkd and user unlock passed the first four samples through 51 seconds after unlock. The composer blanked at 172.27 seconds and suspend-to-idle interrupted USB at 172.72 seconds. The initial trace alone cannot establish ten-minute stability. Camera and Bluetooth crashes recur.

### Frame pacing source review, 16 December

Not yet tested on the tablet. This review compares the atomic results with AOSP `main` sources for `HWC2OnFbAdapter.cpp`, `SurfaceFlinger.cpp` and `Scheduler/src/FrameTargeter.cpp`. Confirm the same lines in the pinned LineageOS 24.0 checkout before relying on them.

* **Why a real present fence can halve the rate.** At each frame start `FrameTargeter::beginFrame` checks the previous present fence. A `-1` fence becomes `NO_FENCE` and never counts as pending. A real fence still unsignaled after a grace of about 1 ms marks the frame pending. `SurfaceFlinger::commit` then skips the frame and schedules the next vsync whenever `debug.sf.enable_gl_backpressure` is true, which is the default. Every frame here is client (GPU) composition. Our fence signals only after the composer's conversion and simpledrm's copy, so a pending check at the next frame start would produce the observed 33 ms cadence. The atomic build is the first to return a real fence. The earlier builds returned `-1` and ran at 47.7 submissions/s.
* **Why vsync prediction may also drift.** The atomic build deletes `PresentFenceIsNotReliable`, so SurfaceFlinger enables `kPresentFences` and feeds each fence signal time into the vsync tracker. The adapter's synthetic vsync runs on a fixed 16.67 ms grid from `CLOCK_MONOTONIC` zero. The simpledrm signal time is copy completion, with no fixed phase relative to that grid. `debug.sf.vsync_reactor_ignore_present_fences=1` removes only this input.
* **Other serial waits in the post path.** The adapter calls `sync_wait(acquireFence, -1)` in `setClientTarget` on the binder thread, so GPU completion is waited for before the CPU conversion starts. simpledrm copies the whole 1200×1920 plane from its shmem shadow to write-combined scanout on every commit, because the composer sends no `FB_DAMAGE_CLIPS`. Each frame makes two full 9.2 MB passes. Damage clipping and a single-copy path are follow-ups, not part of this test.

The `SMT510_PRIVATE_FENCE=1` composer variant needs `SMT510_ATOMIC=1`. It keeps the atomic commit and the composer's own fence wait before reusing a scratch buffer or blanking. It also keeps AOSP's `PresentFenceIsNotReliable` capability and its `-1` present fence. The serial log reports `private_fence=1` on the `atomic plane=` line. Packaging writes it to `runs/kbase-guarded-display-private-fence`, leaving the tested atomic composer unchanged. As with the atomic run, stage the previous `drm-buffer` and `ui-probe.apk` there first. The adapter edits were checked against AOSP `main` in all composer modes. The composer source compiled for 32-bit ARM with `-Wall -Werror` in six flag combinations. The Android build and the tablet run are still open.

Change one input per boot. Keep the kernel, System, Vendor and guard identical to `kbase-guarded-display-fence`.

| Arm | Composer | SurfaceFlinger property | Question |
|---|---|---|---|
| A | `SMT510_ATOMIC=1` (tested Boot) | none | Baseline, about 29.9 submissions/s |
| B | same | `debug.sf.enable_gl_backpressure=0` | Does skipping pending frames cause the 33 ms cadence? |
| C | same | `debug.sf.vsync_reactor_ignore_present_fences=1` | Does the fence timestamp disturb vsync prediction? |
| D | `SMT510_ATOMIC=1 SMT510_PRIVATE_FENCE=1` | none | Does atomic commit with no present fence for SurfaceFlinger restore the earlier rate without invalid fence warnings? |

B and C need no rebuild. Set them in the early-init overlay that already enables `sys.use_memfd`, before SurfaceFlinger starts. Confirm the value with `getprop` in the composer log. For each arm record the first 300 submission intervals, the 30-frame post means, invalid present fence warnings, `dumpsys SurfaceFlinger` missed-frame counters (total, HWC, GPU), the same scrolling workload, and System Server through sleep and wake. If B or D restores the earlier rate, keep the composer's private fence for buffer ownership. Then measure scrolling separately before changing the vsync source.

### Single-copy presentation, 16 December

Not yet tested on the tablet. Each frame currently makes two full 9.2 MB passes. The composer swizzles RGBA into a dumb buffer, then simpledrm copies the whole plane to write-combined scanout. The `SMT510_ZERO_COPY=1` composer (requires `SMT510_ATOMIC=1`) drops the userspace pass. It imports SurfaceFlinger's client-target DMA-BUF with `PRIME_FD_TO_HANDLE` and wraps it in an XBGR8888 framebuffer. It commits that framebuffer directly, so simpledrm's one copy to scanout also swaps red and blue.

* **Kernel.** [linux-6.18-t510-simpledrm-xbgr.patch](../patches/linux-6.18-t510-simpledrm-xbgr.patch) lists XBGR8888 on the simpledrm plane when scanout is XRGB8888. It also adds the XBGR8888 to XRGB8888 case to `drm_fb_blit()`. That case reuses `drm_fb_xrgb8888_to_xbgr8888()`, because swapping red and blue is its own inverse. simpledrm already imports DMA-BUFs through shmem `prime_import_no_map`. Without this patch, `ADDFB2` returns `EINVAL` and the composer logs `XBGR8888 framebuffer failed`.
* **Ownership.** The adapter returns no release fence for the client target. SurfaceFlinger may therefore reuse the buffer as soon as `post` returns. This mode commits with blocking atomic, so the kernel has finished reading before `post` returns. The returned present fence has already signaled, so it cannot trigger backpressure.
* **Cache coherency.** Before copying, simpledrm calls `dma_buf_begin_cpu_access()` on the imported buffer. The composer's gralloc lock reaches the same system-heap `begin_cpu_access` today. Kernel reads therefore get the same cache maintenance the working path relies on.
* **Framebuffer cache.** Four slots, keyed by GEM handle, so `ADDFB2` runs once per client-target buffer. A fifth buffer evicts the least recently used slot, never the one on screen, because `RMFB` would disable the plane. The `lock` column of the 30-frame means now covers import and lookup. `commit` includes the kernel's copy, and `copy` and `unlock` read zero.
* **Changed behaviour.** Blanking still shows a black dumb buffer. Unblank now stays black until the next post instead of restoring the last frame. Up to four imported buffers stay referenced, normally SurfaceFlinger's own three.

Assumptions to check on the tablet:
- The client target's DMA-BUF is `handle->data[0]`, at offset 0, with pitch equal to the gralloc stride × 4.
- The buffer stays linear and CPU-readable. Keep the cached-usage libui overlay, which this build chain already requires.

Check the first frames for correct colours and geometry before timing anything.

Packaging writes to `runs/kbase-guarded-display-fence-zero-copy`, or `…-private-fence-zero-copy` together with `SMT510_PRIVATE_FENCE=1`. It does not build a kernel. The Boot image must come from a kernel built with the new patch, not from `kbase-guarded-display-cache-kernel`.

**Host verification.** [ram-probe/zero-copy-test](../ram-probe/zero-copy-test/run.sh) links the real `drm-composer.c` into a QEMU `/init` with stand-in Android headers. It boots a minimal arm64 6.18.66 kernel with a T510-shaped `simple-framebuffer`: 1200×1920, `x8r8g8b8`, 4800-byte stride, no-map reserved RAM, same `/chosen` cells. The harness posts five system-heap buffers with a padded 1216-pixel stride in the order 0, 1, 2, 0, 1, 2, 3, 4, 0, 4. It checks every scanout pixel through `/dev/mem` after each post, then after blank and after the next post following unblank.

| Kernel | `copy` (current atomic path) | `zero-copy` | `zero-copy` + private fence |
|---|---|---|---|
| 6.18.66 without the patch | pass | refused: plane lists XRGB8888 only, `ADDFB2` returns `EINVAL` | not run |
| 6.18.66 with the patch | pass | pass: 4 slots, on-screen buffer kept, fence already signaled | pass |

Post timings under QEMU TCG are not hardware measurements. The patch also compiled into the full T510 check without warnings. The composer compiled for 32-bit ARM with `-Wall -Werror` in seven flag combinations.

Add two arms to the frame pacing plan, keeping everything else identical to arm A or D:

| Arm | Composer | Kernel | Question |
|---|---|---|---|
| E | `SMT510_ATOMIC=1 SMT510_ZERO_COPY=1` | plus simpledrm XBGR patch | Are colours and geometry correct? Does one copy shorten post time and raise submissions/s against A? |
| F | E plus `SMT510_PRIVATE_FENCE=1` | same | Same against D |

Record the per-frame `lock` and `commit` means, submissions/s, scrolling, and sleep and wake. If colours are wrong, check `data[0]` and the buffer offset first. If a frame shows stale tiles, check cache maintenance.

## 4. Restore and record

- [ ] Restore the matching baseline for each changed partition, verify the restored content, and confirm LineageOS boots to `sys.boot_completed=1` on 4.4.302. This first multi-image session qualifies rollback as well as the candidate.
- [ ] Save the run under `work/kernel-port/runs/<run-id>/` with the build manifest, image hashes, TWRP inventory, written ranges, readbacks, serial and Android logs, and the rollback result.
- [ ] After a boot pass, proceed to display, touch, audio, Wi-Fi, charging, suspend and separate disposable-storage encryption tests. Use short, repeatable battery workloads after those interfaces pass. [Qualification checklist](roadmap.md)
