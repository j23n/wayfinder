#!/bin/bash
# Builds opening-hours-rs with the C functions in src/lib.rs for iPhone, the simulator, the Mac and Linux, into
# Kit/Binaries. Needs Rust (rustup), and Clang where the C compiler isn't Apple's. It works on Linux and on a Mac.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
work=${CARGO_TARGET_DIR:-$here/../../.build/opening-hours}
out=$here/../Binaries
version=$(sed -n 's/^version = "\(.*\)"/\1/p' "$here/Cargo.toml" | head -1)
export CARGO_TARGET_DIR=$work IPHONEOS_DEPLOYMENT_TARGET=26.0 MACOSX_DEPLOYMENT_TARGET=26.0
[ "$(uname)" = Darwin ] || export CC_aarch64_apple_darwin=${CLANG:-clang}

apple=$out/COpeningHours.xcframework linux=$out/COpeningHoursLinux.artifactbundle
rm -rf "$apple" "$linux"

add() { # target, folder
  rustup target add "$1"
  (cd "$here" && cargo build --locked --release --lib --target "$1")
  mkdir -p "$2/Headers/COpeningHours"
  cp "$work/$1/release/libopening_hours_c.a" "$2/libCOpeningHours.a"
  cp "$here/include/"* "$2/Headers/COpeningHours/"
}
add aarch64-apple-ios "$apple/ios-arm64"
add aarch64-apple-ios-sim "$apple/ios-arm64-simulator"
add aarch64-apple-darwin "$apple/macos-arm64"
add x86_64-unknown-linux-gnu "$linux/x86_64-unknown-linux-gnu"
cp "$here/Info.plist" "$apple/"
sed "s/VERSION/$version/" "$here/info.json" > "$linux/info.json"
du -sh "$apple" "$linux"
