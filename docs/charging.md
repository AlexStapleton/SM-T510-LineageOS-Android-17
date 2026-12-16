# SM-T510 charging investigation

## What was running

The December 15 atomic display run used the Linux 6.18.66 image with SHA-256 `ae07617506841b01738b9cea1e5d8876fc3fc96e59d742af7ec7afa91cbc9d14`. Its saved config enables BATTERY_S2MU005_FG and disables CHARGER_S2MU005_T510_INHIBIT. Its embedded device tree contains the gauge at 0x3b. The charger at 0x3d and S2MM005 USB-C provider were absent. The reference charger source existed on disk without a Kbuild entry in this tree.

The desktop patch derives battery status from signed pack current. It never registers the USB power supply. Android reported USB power absent, discharging, 26% and 3.734 V. The diagnostic shell lacked permission to read net current. Later, Team Win showed 9%. There was no uninterrupted record of cable state, charge mode, temperature or input budget between those observations. The cause of net discharge remains open.

Recovery restored the November 28 LineageOS Boot and System images with matching readbacks. Vendor matched and was left untouched. Android completed startup on 4.4.302. With the screen asleep, USB power was present, the charge counter increased from 606000 to 618000 µAh and the last average current was +428 mA. This is a different workload and state of charge from the earlier 6.18 tests.

## What the older captures establish

* The December 5 passive test near full charge had 13 attached samples between +46.6 and +91.6 mA and eight detached samples between −468.3 and −420.4 mA. The gadget still reported configured during detach. Mode 2 survived the entire cable cycle.
* The December 6 combined idle and Type-C test showed input limit code 8. Samsung's `s2mu005_get_input_current_limit` decodes this as 500 mA. This is a programmed ceiling from a different run. It establishes neither the negotiated supply nor actual input current on the desktop.
* The later cable IRQ test saw the IRQ count stick at one. The new diagnostic polls instead of relying on that interrupt. It cannot manage charge safety in suspend.

## Offline changes

[USB input observer](../ram-probe/t510-input.c) registers a read-only USB supply for PMIC revision 4. It brackets status reads with a second VBUS sample, rejects inconsistent reads and separates usable input from current into the pack. The kernel logs mode, input, limit, event, watchdog, net current, pack voltage, state of charge and temperature every five polls or on a change. The work freezes during suspend. No charger writes, USB role changes or threshold overrides are included.

[Controller patch](../patches/linux-6.18-t510-sink-checks.patch) is a **separate compile-only experiment**. The reference code could raise a low source budget from a BC1.2 hint or stale gadget allocation. It also attempted watchdog disable even when the stop write failed. The patch caps requests at the reported source budget, requires a gadget allocation for ordinary data ports, checks mode and limit readback, and retries an unconfirmed stop before another charge request. These are latent issues in unused code. They did not cause the observed discharge. The active controller and observer must never own the same I²C address together.

### Reproduce offline

Use an isolated copy of the configured 6.18.66 build tree with the base board patch, before applying the desktop changes. Set REPO to this repository and VENDOR to the local Samsung kernel checkout containing revision `00e4b9481434f9b0b644925a9bb2feaf3940219d`.

```sh
git apply "$REPO/patches/linux-6.18-desktop.patch"
git apply "$REPO/patches/linux-6.18-t510-pack-telemetry.patch"
bash "$REPO/ram-probe/stage-t510-input.sh"
bash "$REPO/ram-probe/check-t510-pack.sh" "$VENDOR"
git apply "$REPO/patches/linux-6.18-t510-sink-checks.patch"
make ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu- drivers/power/supply/s2mu005_charger.o
python3 "$REPO/ram-probe/check-t510-input.py"
```

The host checks passed all 4096 ADC codes, 41 table points, 52,026 budget combinations, a normal stop and four simulated error paths. Optional log arguments replayed the 22 passive and 52 combined cable snapshots. Both sequences produced online, offline, online. The gauge, USB observer and separate charger objects compiled for ARM64. Device-tree checks passed. No bootable replacement or hardware charging pass is claimed.

## Before another extended 6.18 test

1. Keep 4.4.302 installed while charging. Use a short, supervised RAM-only test from a well-charged baseline with verified rollback available. Compare the same cable and supply. End the test on a sustained negative current trend, a fault or missing temperature data. Do not leave an experimental kernel running unattended.
2. First measure USB connected under a light load, then compare idle and display load. Verify pack temperature independently, ensure the shell and Android agree with kernel input events and check the sign of net current. Repeat after a cable cycle. Record host current with an external meter if available. A positive online flag alone cannot pass charging.
3. If USB is present and current falls with display load, measure backlight and SoC power before tuning input. If the PMIC reports a fault, investigate that event and watchdog history. If input is absent, validate connector state and the 5 V sink contract. Never infer more available current from a cable type alone.
4. Integrate the PMIC parent, charger and Type-C provider only after checking board resources, source current validity, thermal cutoffs, unplug handling, fault shutdown and suspend behavior. The reference controller currently stops charging in suspend. Require measured charge gain and thermal protection across sleep and wake before resuming extended Android tests.
