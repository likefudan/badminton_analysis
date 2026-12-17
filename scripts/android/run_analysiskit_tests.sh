#!/usr/bin/env bash
# Build AnalysisKit's tests for arm64 Android and run them on a running emulator (see android/PHASE0.md §3).
# usage: scripts/android/run_analysiskit_tests.sh [TestCase or Class/test] ; extra env, e.g. BADMINTON_GOLDEN_DIR=<dir
# on the device>, is passed through when set in ON_DEVICE_ENV="BADMINTON_GOLDEN_DIR=/data/local/tmp/ak/autocal".
set -euo pipefail
export ANDROID_NDK_HOME=${ANDROID_NDK_HOME:-/opt/homebrew/share/android-ndk}
SDK=${ANDROID_SDK_ROOT:-/opt/homebrew/share/android-commandlinetools}
SWIFT=${SWIFT:-$HOME/Library/Developer/Toolchains/swift-6.4.3-RELEASE.xctoolchain/usr/bin/swift}
BUILD=${BUILD:-${TMPDIR:-/tmp}/ak-android-build}
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
ADB=$SDK/platform-tools/adb
(cd "$ROOT/ios/AnalysisKit" && "$SWIFT" build --build-tests --swift-sdk aarch64-unknown-linux-android28 --scratch-path "$BUILD")
P=$BUILD/out/Products/Debug-android-aarch64
LIBS=$(ls -d "$HOME"/Library/org.swift.swiftpm/swift-sdks/swift-*android*/swift-android/swift-resources/usr/lib/swift-aarch64/android | tail -1)
CXX=$(find "$ANDROID_NDK_HOME/toolchains/llvm/prebuilt" -path "*aarch64-linux-android/libc++_shared.so" | head -1)
$ADB shell mkdir -p /data/local/tmp/ak
$ADB push "$P/AnalysisKitTests-test-runner" "$P/AnalysisKitTests.so" "$P/AnalysisKit_AnalysisKit.bundle" \
  "$P/AnalysisKit_AnalysisKitTests.bundle" "$LIBS"/*.so "$CXX" /data/local/tmp/ak/ >/dev/null
$ADB shell "cd /data/local/tmp/ak && chmod +x AnalysisKitTests-test-runner && ${ON_DEVICE_ENV:-} LD_LIBRARY_PATH=. ./AnalysisKitTests-test-runner ${1:-}"
