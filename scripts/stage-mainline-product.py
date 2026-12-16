#!/usr/bin/env python3
"""Add the SM-T510 6.18 source-build profile to the pinned device checkout."""

import argparse
from pathlib import Path
import subprocess


DEVICE_REVISION = '87313db641d21e298faf99425dca9c8fd95d83df'
PRODUCT = 'lineage_gta3xlwifi_mainline'


def replace_once(contents, original, replacement):
    if contents.count(original) != 1:
        raise SystemExit(f'Unexpected device file contents near {original!r}')
    return contents.replace(original, replacement, 1)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('android_top', type=Path)
    board = parser.parse_args().android_top / 'device/samsung/gta3xlwifi'
    git = ['git', '-C', str(board)]
    if subprocess.check_output(git + ['rev-parse', 'HEAD'], text=True).strip() != DEVICE_REVISION:
        raise SystemExit('Device checkout does not match the pinned Android 17 revision')

    def original(path):
        return subprocess.check_output(git + ['show', f'HEAD:{path}'], text=True)

    products = original('AndroidProducts.mk')
    products += f'\nPRODUCT_MAKEFILES += $(LOCAL_DIR)/{PRODUCT}.mk\n'
    products += f'COMMON_LUNCH_CHOICES += {PRODUCT}-aosp_current-userdebug\n'
    product = replace_once(original('lineage_gta3xlwifi.mk'),
                           'PRODUCT_NAME := lineage_gta3xlwifi\n', f'PRODUCT_NAME := {PRODUCT}\n')
    # Android product makefiles are evaluated while listing products, before
    # the selected product's inherited device variables are resolved.
    product += '\nPRODUCT_SYSTEM_DEFAULT_PROPERTIES += ro.kernel.ebpf.supported=true\n'
    product += 'PRODUCT_SYSTEM_DEFAULT_PROPERTIES += ro.gta3xlwifi.legacy_networking=false\n'
    product += 'PRODUCT_BUILD_RECOVERY_IMAGE := false\n'
    product += 'PRODUCT_BUILD_PRODUCT_IMAGE := false\n'
    fstab_copy = ('$(LOCAL_PATH)/rootdir/etc/fstab.exynos7904:'
                  '$(TARGET_COPY_OUT_ROOT)/fstab.exynos7904')
    product += ('PRODUCT_COPY_FILES += device/samsung/gta3xlwifi/rootdir/etc/fstab.mainline:'
                '$(TARGET_COPY_OUT_ROOT)/fstab.exynos7904\n')
    device = replace_once(original('device.mk'),
                          'ro.hardware=exynos7904 \\\n    ro.kernel.ebpf.supported=false',
                          'ro.hardware=exynos7904')
    device = replace_once(device, 'PRODUCT_SYSTEM_DEFAULT_PROPERTIES += ro.gta3xlwifi.legacy_networking=true\n', '')
    recovery_helper = 'PRODUCT_PACKAGES += gta3xlwifi_recovery_header_sync\n'
    device = replace_once(device, recovery_helper, '')
    device = replace_once(device, f'    {fstab_copy} \\\n', '')
    legacy = original('lineage_gta3xlwifi.mk')
    legacy += '\nPRODUCT_SYSTEM_DEFAULT_PROPERTIES += ro.kernel.ebpf.supported=false\n'
    legacy += 'PRODUCT_SYSTEM_DEFAULT_PROPERTIES += ro.gta3xlwifi.legacy_networking=true\n'
    legacy += recovery_helper
    legacy += f'PRODUCT_COPY_FILES += {fstab_copy.replace("$(LOCAL_PATH)", "device/samsung/gta3xlwifi")}\n'
    config = replace_once(original('BoardConfig.mk'), 'SOONG_CONFIG_gta3xlwifi_legacy_networking := true',
                          f'ifeq ($(TARGET_PRODUCT),{PRODUCT})\n'
                          'SOONG_CONFIG_gta3xlwifi_legacy_networking := false\n'
                          'else\nSOONG_CONFIG_gta3xlwifi_legacy_networking := true\nendif')
    for setting in ('BOARD_PRODUCTIMAGE_PARTITION_SIZE := 327155712',
                    'BOARD_PRODUCTIMAGE_FILE_SYSTEM_TYPE := ext4'):
        config = replace_once(config, setting, f'ifneq ($(TARGET_PRODUCT),{PRODUCT})\n{setting}\nendif')
    config = replace_once(config, 'TARGET_COPY_OUT_PRODUCT := product',
                          f'ifeq ($(TARGET_PRODUCT),{PRODUCT})\nTARGET_COPY_OUT_PRODUCT := system/product\n'
                          'else\nTARGET_COPY_OUT_PRODUCT := product\nendif')
    removable_fs = 'BOARD_SEPOLICY_M4DEFS += gta3xlwifi_stock_removable_fs=true'
    config = replace_once(config, removable_fs, removable_fs + '\n'
                          f'ifeq ($(TARGET_PRODUCT),{PRODUCT})\n'
                          'BOARD_SEPOLICY_M4DEFS += gta3xlwifi_strict_legacy_vendor=true\nendif')
    fstab = replace_once(original('rootdir/etc/fstab.exynos7904'),
                         '/dev/block/platform/13500000.dwmmc0/by-name/product /product ext4 ro wait,first_stage_mount\n',
                         '# Product content is packaged in /system/product.\n')
    boot = original('mkbootimg.mk')
    # The existing rules package the 4.4 kernel directly. Fail explicitly if
    # asked to build a flashable boot or recovery image for the new variant.
    boot = (f'ifeq ($(TARGET_PRODUCT),{PRODUCT})\n'
            'ifneq ($(strip $(INSTALLED_BOOTIMAGE_TARGET) $(INSTALLED_RECOVERYIMAGE_TARGET)),)\n'
            '$(INSTALLED_BOOTIMAGE_TARGET) $(INSTALLED_RECOVERYIMAGE_TARGET):\n'
            '\t$(hide) echo "SM-T510 mainline boot and recovery packaging must use uniLoader" >&2\n'
            '\t$(hide) exit 1\nendif\nelse\n' + boot + '\nendif\n')
    updates = {
        'AndroidProducts.mk': products,
        'lineage_gta3xlwifi.mk': legacy,
        f'{PRODUCT}.mk': product,
        'device.mk': device,
        'BoardConfig.mk': config,
        'mkbootimg.mk': boot,
        'rootdir/etc/fstab.mainline': fstab,
    }
    for path, contents in updates.items():
        destination = board / path
        if destination.exists() and destination.read_text() != contents:
            if path in (f'{PRODUCT}.mk', 'rootdir/etc/fstab.mainline') or destination.read_text() != original(path):
                raise SystemExit(f'Refusing to overwrite local changes in {destination}')
    for path, contents in updates.items():
        (board / path).write_text(contents)
    print(f'Staged {PRODUCT}-aosp_current-userdebug')


if __name__ == '__main__':
    main()
