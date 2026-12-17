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
# libLiteRt.so to link against: the same version as the app's Gradle dependency (which packages it)
LITERT=$(sed -n 's/^litert = "\(.*\)"/\1/p' "$ROOT/android/gradle/libs.versions.toml")
LITERT_SHA256=d57fc1475b85bad770c9cfd3cf6fecb75cb7d9b74029b9f1da3a7f9c314a9bd8  # litert-2.4.2.aar
LT=$BUILD/litert-$LITERT
if [[ ! -f "$LT/libLiteRt.so" ]]; then
  mkdir -p "$LT"
  curl -fsSL -o "$LT/litert.aar" "https://dl.google.com/android/maven2/com/google/ai/edge/litert/litert/$LITERT/litert-$LITERT.aar"
  echo "$LITERT_SHA256  $LT/litert.aar" | shasum -a 256 -c - >/dev/null || { echo "litert-$LITERT.aar: wrong sha256 (update LITERT_SHA256 with the version)"; exit 1; }
  unzip -p "$LT/litert.aar" jni/arm64-v8a/libLiteRt.so > "$LT/libLiteRt.so"
fi
(cd "$ROOT/android/native" && "$SWIFT" build -c release --swift-sdk aarch64-unknown-linux-android28 \
    --scratch-path "$BUILD" -Xswiftc -DDEBUG -Xlinker -L"$LT")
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
    [[ -f "$J/$dep" || $dep == libLiteRt.so ]] && continue  # libLiteRt.so: from the Gradle dependency
    if [[ -f "$LIBS/$dep" ]]; then cp "$LIBS/$dep" "$J/"; todo+=("$dep"); fi
  done
done
cp "$CXX" "$J/"
cp -R "$P/AnalysisKit_AnalysisKit.bundle" "$OUT/assets/swift/"
cp "$ROOT/ios/AnalysisKit/Tests/AnalysisKitTests/Fixtures/synthetic.json" "$OUT/assets/selftest/"
du -sh "$J" | sed 's/^/native libraries: /'
