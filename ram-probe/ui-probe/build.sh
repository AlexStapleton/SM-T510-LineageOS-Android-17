#!/usr/bin/env bash
set -euo pipefail
probe=$(realpath "$(dirname "$0")")
platform=$(realpath "${1:?Pass the Android source directory}")
output=$(realpath "${2:?Pass the output APK}")
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
mkdir -p "$stage/classes" "$stage/dex"
cd "$platform"
host=$PWD/out-smt510-mainline/host/linux-x86
jdk=$PWD/prebuilts/jdk/jdk21/linux-x86/bin
sdk=prebuilts/sdk/current/public/android.jar
keys=build/make/target/product/security
"$jdk/javac" --release 8 -classpath "$sdk" -d "$stage/classes" "$probe/PatternActivity.java"
"$jdk/jar" cf "$stage/classes.jar" -C "$stage/classes" .
"$jdk/java" -cp "$host/framework/d8.jar" com.android.tools.r8.D8 \
    --min-api 30 --lib "$sdk" --output "$stage/dex" "$stage/classes.jar"
"$host/bin/aapt2" link -I "$sdk" --manifest "$probe/AndroidManifest.xml" -o "$stage/base.apk"
(cd "$stage/dex" && zip -q -j "$stage/base.apk" classes.dex)
"$host/bin/zipalign" -f 4 "$stage/base.apk" "$stage/aligned.apk"
"$jdk/java" -Djava.library.path="$host/lib64" -jar "$host/framework/signapk.jar" \
    "$keys/testkey.x509.pem" "$keys/testkey.pk8" "$stage/aligned.apk" "$output"
"$host/bin/aapt2" dump badging "$output" | head -5
