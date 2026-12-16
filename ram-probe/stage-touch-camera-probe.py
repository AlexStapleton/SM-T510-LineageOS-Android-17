#!/usr/bin/env python3

import hashlib
import sys
from pathlib import Path


def replace_once(path, old, new):
    source = path.read_text()
    if source.count(old) != 1:
        raise ValueError(f"Unexpected source in {path}")
    path.write_text(source.replace(old, new))


def main():
    reference = Path(sys.argv[1]).read_bytes()
    if hashlib.sha256(reference).hexdigest() != (
        "ef9abbaa7d73b80b8b297617284a806405f0080c081d04e7d192f0296d2777d8"
    ):
        raise ValueError("Unexpected FTS1BA90A reference driver")
    driver = Path("drivers/input/touchscreen/fts1ba90a.c")
    with driver.open("xb") as stream:
        stream.write(reference)
    marker = "\t\tinput_mt_report_slot_state(ts->input, tool, true);"
    replace_once(
        driver, marker,
        "\t\tif (action == FTS_ACTION_PRESS && tool == MT_TOOL_FINGER)\n"
        '\t\t\tdev_info_once(&ts->client->dev, "SMT510_TOUCH: finger press received\\n");\n'
        + marker,
    )

    open_return = "\tputname(tmp);\n\treturn fd;\n}"
    replace_once(Path("fs/open.c"), open_return, r'''
	/* Trace only this trial's camera processes and relevant device or HAL opens. */
	if ((!strcmp(current->comm, "provider@4.0-se") ||
	     !strcmp(current->comm, "cameraserver")) &&
	    (strstarts(tmp->name, "/dev/video") ||
	     strstarts(tmp->name, "/dev/media") ||
	     strstarts(tmp->name, "/dev/v4l-subdev") ||
	     strstarts(tmp->name, "/sys/class/camera") ||
	     strstarts(tmp->name, "/sys/class/video4linux") ||
	     (strstarts(tmp->name, "/vendor/") &&
	      (strstr(tmp->name, "/camera.") || strstr(tmp->name, "libexynoscamera"))))) {
		static atomic_t camera_open_messages = ATOMIC_INIT(0);

		if (atomic_read(&camera_open_messages) < 100 &&
		    atomic_inc_return(&camera_open_messages) <= 100)
			pr_info("SMT510_CAMERA_OPEN: %s %s result=%d\n",
				current->comm, tmp->name, fd);
	}
''' + open_return)


if __name__ == "__main__":
    main()
