#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$PWD"
SRC="$ROOT/build/SDL"
DD="$ROOT/build/SDLDerivedData"
OUT="$ROOT/build/SDL3.xcframework"
mkdir -p "$ROOT/build"

if [ ! -d "$SRC/.git" ]; then
  git clone --depth 1 https://github.com/libsdl-org/SDL.git "$SRC"
else
  git -C "$SRC" fetch --depth 1 origin
  git -C "$SRC" reset --hard FETCH_HEAD
fi

PROJECT="$SRC/Xcode/SDL/SDL.xcodeproj"
if [ ! -d "$PROJECT" ]; then
  echo "SDL3 Xcode project not found at $PROJECT" >&2
  exit 2
fi

xcodebuild -project "$PROJECT" -target SDL3 -configuration Release \
  -sdk iphoneos SYMROOT="$DD/device" OBJROOT="$DD/device/Intermediates.noindex" \
  SKIP_INSTALL=NO BUILD_LIBRARY_FOR_DISTRIBUTION=YES CODE_SIGNING_ALLOWED=NO build
xcodebuild -project "$PROJECT" -target SDL3 -configuration Release \
  -sdk iphonesimulator SYMROOT="$DD/simulator" OBJROOT="$DD/simulator/Intermediates.noindex" \
  SKIP_INSTALL=NO BUILD_LIBRARY_FOR_DISTRIBUTION=YES CODE_SIGNING_ALLOWED=NO build

DEVICE="$DD/device/Release-iphoneos/SDL3.framework"
SIM="$DD/simulator/Release-iphonesimulator/SDL3.framework"
test -d "$DEVICE" && test -d "$SIM" || {
  echo "SDL3.framework output missing; inspect xcodebuild target/product names." >&2
  exit 3
}
rm -rf "$OUT"
xcodebuild -create-xcframework -framework "$DEVICE" -framework "$SIM" -output "$OUT"
echo "Created $OUT"
