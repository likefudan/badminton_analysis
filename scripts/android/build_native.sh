#!/usr/bin/env bash
# Build android/native (AnalysisKit + the JNI layer) for arm64 Android and lay it out for Gradle:
#   <out>/jniLibs/arm64-v8a/  libBANative.so, the Swift runtime libraries it needs, libc++_shared.so
#   <out>/assets/swift/       AnalysisKit_AnalysisKit.bundle (the pro reference, coach texts)
#   <out>/assets/selftest/    synthetic.json (AnalysisKit's golden fixture, for Native.selfTest)
# usage: scripts/android/build_native.sh <out>   (app/build.gradle.kts runs it before every build)
#
# Built with -DDEBUG only so that SwiftPM's resource accessor honours PACKAGE_RESOURCE_BUNDLE_PATH (the
# app sets it to where it copied the bundle; an APK has no folder next to the library). AnalysisKit has no
# `#if DEBUG` code, so nothing else changes; optimisation stays -O.
set -euo pipefail
OUT=${1:?out dir}
export ANDROID_NDK_HOME=${ANDROID_NDK_HOME:-/opt/homebrew/share/android-ndk}
SWIFT=${SWIFT:-$HOME/Library/Developer/Toolchains/swift-6.4.3-RELEASE.xctoolchain/usr/bin/swift}
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
BUILD=${SWIFT_BUILD_DIR:-$ROOT/android/native/.build-android}
(cd "$ROOT/android/native" && "$SWIFT" build -c release --swift-sdk aarch64-unknown-linux-android28 \
    --scratch-path "$BUILD" -Xswiftc -DDEBUG)
P=$(ls -d "$BUILD"/out/Products/Release-android-aarch64 2>/dev/null || ls -d "$BUILD"/aarch64-unknown-linux-android28/release)
LIBS=$(ls -d "$HOME"/Library/org.swift.swiftpm/swift-sdks/swift-*android*/swift-android/swift-resources/usr/lib/swift-aarch64/android | tail -1)
CXX=$(find "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" -path "*aarch64-linux-android/libc++_shared.so" | head -1)
READELF=$(find "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" -name llvm-readelf | head -1)
J=$OUT/jniLibs/arm64-v8a
rm -rf "$OUT" && mkdir -p "$J" "$OUT/assets/swift" "$OUT/assets/selftest"
cp "$P/libBANative.so" "$J/"
# the Swift runtime libraries libBANative.so needs, followed through their own needs
todo=(libBANative.so)
while ((${#todo[@]})); do
  lib=${todo[0]}; todo=("${todo[@]:1}")
  for dep in $("$READELF" -d "$J/$lib" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p'); do
    [[ -f "$J/$dep" ]] && continue
    if [[ -f "$LIBS/$dep" ]]; then cp "$LIBS/$dep" "$J/"; todo+=("$dep"); fi
  done
done
cp "$CXX" "$J/"
cp -R "$P/AnalysisKit_AnalysisKit.bundle" "$OUT/assets/swift/"
cp "$ROOT/ios/AnalysisKit/Tests/AnalysisKitTests/Fixtures/synthetic.json" "$OUT/assets/selftest/"
du -sh "$J" | sed 's/^/native libraries: /'
