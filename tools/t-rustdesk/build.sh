#!/usr/bin/env bash
set -euo pipefail
abi=arm64-v8a
target=aarch64-linux-android
export TAILNET_LIB_DIR="$PWD/flutter/android/app/src/main/jniLibs/$abi"
mkdir -p "$TAILNET_LIB_DIR"
if [[ ${1:-all} != apk ]]; then
  toolchain="$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/linux-x86_64"
  (
    cd android-tailnet
    go test -mod=readonly ./...
    GOOS=android GOARCH=arm64 CGO_ENABLED=1 CC="$toolchain/bin/aarch64-linux-android30-clang" \
      go build -mod=readonly -trimpath -buildmode=c-shared -ldflags='-s -w -extldflags=-Wl,-soname,libtailnet.so,-z,max-page-size=16384' \
        -o "$TAILNET_LIB_DIR/libtailnet.so" .
  )
  rm -f "$TAILNET_LIB_DIR/libtailnet.h"
  cargo ndk --platform 30 --target "$target" build --locked --release --lib --features flutter,hwcodec
  cp "target/$target/release/liblibrustdesk.so" "$TAILNET_LIB_DIR/librustdesk.so"
  cp "$toolchain/sysroot/usr/lib/aarch64-linux-android/libc++_shared.so" "$TAILNET_LIB_DIR/"
fi
[[ ${1:-all} != native ]] || exit 0
# Sign with the fork key only in the isolated publication job.
sed -i 's/signingConfig signingConfigs.release/signingConfig signingConfigs.debug/' flutter/android/app/build.gradle
code=$(sed -nE 's/^version: [^+]+\+([0-9]+).*/\1/p' flutter/pubspec.yaml)
[[ $code =~ ^[0-9]+$ ]]
sed -i 's/org.gradle.jvmargs=-Xmx1024M/org.gradle.jvmargs=-Xmx2g/' flutter/android/gradle.properties
cd flutter
flutter pub get --enforce-lockfile
flutter test --no-pub test/fork_release_test.dart test/tailnet_page_test.dart
flutter build apk --no-pub --release --target-platform android-arm64 --split-per-abi \
  --build-name "$VERSION-t$REVISION" --build-number "$((code * 1000 + REVISION))"
mkdir -p ../dist
cp build/app/outputs/flutter-apk/app-arm64-v8a-release.apk "../dist/t-rustdesk_stable_${VERSION}-t${REVISION}_${abi}.apk"
