#!/usr/bin/env python3
"""Replace the Samsung default Keymaster declaration for the guarded boot."""

import sys
import xml.etree.ElementTree as ET
from pathlib import Path


def main():
    manifest = Path(sys.argv[1])
    root = ET.parse(manifest).getroot()
    legacy = [
        hal for hal in root.findall("hal")
        if hal.findtext("name") == "android.hardware.keymaster"
    ]
    if len(legacy) != 1 or legacy[0].findtext("fqname") != "@4.0::IKeymasterDevice/default":
        raise ValueError("Unexpected Samsung Keymaster HAL declaration")
    root.remove(legacy[0])
    for namespace, version, interface in (
        ("keymint", 4, "IKeyMintDevice"),
        ("keymint", 3, "IRemotelyProvisionedComponent"),
        ("secureclock", 1, "ISecureClock"),
        ("sharedsecret", 1, "ISharedSecret"),
    ):
        name = f"android.hardware.security.{namespace}"
        instance = f"{interface}/default"
        if any(hal.findtext("name") == name and instance in [
            node.text for node in hal.findall("fqname")
        ] for hal in root.findall("hal")):
            raise ValueError(f"Duplicate {name}/{instance}")
        hal = ET.SubElement(root, "hal", format="aidl")
        ET.SubElement(hal, "name").text = name
        ET.SubElement(hal, "version").text = str(version)
        ET.SubElement(hal, "fqname").text = instance
    ET.indent(root)
    ET.ElementTree(root).write(manifest, encoding="utf-8", xml_declaration=True)


if __name__ == "__main__":
    main()
