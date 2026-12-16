#!/usr/bin/env python3
"""Rebuild only the libui mapper translation unit with Soong's legacy option."""

import os
from pathlib import Path
import shlex
import subprocess
import sys

platform, artifacts, system = (Path(arg).resolve(strict=True) for arg in sys.argv[1:])
os.chdir(platform)
ninja = "prebuilts/build-tools/linux-x86/bin/ninja"
out = Path("out-smt510-mainline")
graph = out / "combined-lineage_gta3xlwifi_mainline.ninja"
intermediates = out / "soong/.intermediates/frameworks/native/libs/ui/libui"
compilation_unit = "frameworks/native/libs/ui/GraphicBufferMapper.cpp"

def execute_recipe(recipe, replacements, extra=()):
    command = shlex.split(recipe)
    environment = os.environ.copy()
    while "=" in command[0] and not command[0].startswith("-"):
        key, value = command.pop(0).split("=", 1)
        environment[key] = value
    command = [replacements.get(arg, arg) for arg in command]
    subprocess.run([*command, *extra], env=environment, check=True)

def elf_signature(path):
    dynamic = subprocess.check_output(["readelf", "-Wd", path], text=True)
    entries = sorted(line.split("[", 1)[1].split("]", 1)[0]
                     for line in dynamic.splitlines() if "(NEEDED)" in line or "(SONAME)" in line)
    symbols = subprocess.check_output(["readelf", "-W", "--dyn-syms", path], text=True)
    exports = set()
    for row in symbols.splitlines():
        fields = row.split()
        if len(fields) >= 8 and fields[0].endswith(":") and fields[6] != "UND":
            exports.add((fields[3], fields[4], fields[5], fields[7]))
    return entries, exports

cache_test = os.environ.get("SMT510_CACHE_TEST") == "1"
for libdir, arch in (("lib64", "arm64"), ("lib", "arm")):
    if cache_test and arch != "arm64":
        continue
    destination = artifacts / libdir
    destination.mkdir(exist_ok=True)
    variant = intermediates / f"android_{arch}_armv8-a_shared"
    target = variant / "libui.so"
    installed = destination / "installed-libui.so"
    subprocess.run(["debugfs", "-R", f"dump /system/{libdir}/libui.so {installed}", system],
                   check=True)
    if installed.read_bytes() != target.read_bytes():
        raise SystemExit(f"{libdir}: saved Soong output differs from the installed System")

    commands = subprocess.check_output([ninja, "-f", graph, "-t", "commands", target],
                                       text=True).splitlines()
    compile_recipe, = (line for line in commands
                       if line.endswith(f" {compilation_unit}") and f" {variant}/obj/" in line)
    arguments = shlex.split(compile_recipe)
    original_object = arguments[arguments.index("-o") + 1]
    patched_object = str(destination / "GraphicBufferMapper.o")
    compile_paths = {original_object: patched_object,
                     original_object + ".d": patched_object + ".d"}
    execute_recipe(compile_recipe, compile_paths, ["-DLEGACY_GRALLOC"])

    unstripped = str(variant / "unstripped/libui.so")
    rsp = unstripped + ".rsp"
    link_recipe, = (line for line in commands if f" @{rsp} " in line)
    link_inputs = Path(rsp).read_text()
    if link_inputs.count(original_object) != 1:
        raise SystemExit(f"{libdir}: mapper object missing or ambiguous in linker inputs")
    staged_rsp = destination / "libui.so.rsp"
    link_inputs = link_inputs.replace(original_object, patched_object)
    if cache_test:
        unit = compilation_unit.replace("Mapper", "Allocator")
        recipe, = (line for line in commands if line.endswith(f" {unit}") and f" {variant}/obj/" in line)
        args = shlex.split(recipe)
        obj = args[args.index("-o") + 1]
        new_obj = str(destination / "GraphicBufferAllocator.o")
        if link_inputs.count(obj) != 1:
            raise SystemExit("unexpected allocator object count")
        source = Path(unit).read_text()
        edits = [
            ("namespace android {", Path(__file__).with_name("display-cache.inc").read_text()),
            ("    auto result = mAllocator->allocate(request);", """    const auto requested = t510Usage(request.requestorName, request.width, request.height,
                                     request.format, request.layerCount, request.usage);
    if (requested != request.usage) {
        auto cpuRequest = request;
        cpuRequest.usage = requested;
        auto cpuResult = allocate(cpuRequest);
        if (cpuResult.status == NO_ERROR) return cpuResult;
        ALOGW("T510CACHE retry original allocation rc=%d", cpuResult.status);
    }
    auto result = mAllocator->allocate(request);"""),
            ("    status_t error = mAllocator->allocate(requestorName, width, height, format, layerCount, usage,",
             """    auto originalUsage = usage;
    usage = t510Usage(requestorName, width, height, format, layerCount, usage);
    status_t error = mAllocator->allocate(requestorName, width, height, format, layerCount, usage,"""),
            ("                                          stride, handle, importBuffer);",
             """                                          stride, handle, importBuffer);
    if (error != NO_ERROR && usage != originalUsage) {
        ALOGW("T510CACHE retry original legacy allocation rc=%d", error);
        usage = originalUsage;
        error = mAllocator->allocate(requestorName, width, height, format, layerCount, usage,
                                     stride, handle, importBuffer);
    }""")]
        for old, new in edits:
            if source.count(old) != 1:
                raise SystemExit(f"unexpected allocator source at {old}")
            source = source.replace(old, new)
        staged = destination / "GraphicBufferAllocator.cpp"
        staged.write_text(source)
        execute_recipe(recipe, {unit: str(staged), obj: new_obj, obj + ".d": new_obj + ".d"},
                       ["-iquote", str(Path(unit).parent)])
        link_inputs = link_inputs.replace(obj, new_obj)
    staged_rsp.write_text(link_inputs)
    patched_unstripped = str(destination / "libui.unstripped.so")
    execute_recipe(link_recipe, {unstripped: patched_unstripped, "@" + rsp: "@" + str(staged_rsp)})
    original_stripped = str(variant / "before_final_validations/libui.so")
    strip_recipe, = (line for line in commands if f" -i {unstripped} -o {original_stripped} " in line)
    patched = destination / "libui.so"
    execute_recipe(strip_recipe, {unstripped: patched_unstripped, original_stripped: str(patched),
                                 original_stripped + ".d": str(patched) + ".d"})
    if elf_signature(installed) != elf_signature(patched):
        raise SystemExit(f"{libdir}: dynamic dependencies or exported symbol ABI changed")
    if installed.read_bytes() == patched.read_bytes():
        raise SystemExit(f"{libdir}: compiled library did not change")
    print(f"{libdir}: pinned sources rebuilt with LEGACY_GRALLOC; exports and dependencies match",
          flush=True)
