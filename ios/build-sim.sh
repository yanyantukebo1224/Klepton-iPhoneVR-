#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

DERIVED_DATA="${DERIVED_DATA:-$PWD/build/DerivedData}"
DESTINATION="${DESTINATION:-generic/platform=iOS Simulator}"
mkdir -p "$DERIVED_DATA" "$PWD/build/ccache"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "xcodegen is required: brew install xcodegen" >&2
  exit 2
fi

if [ ! -d "$PWD/build/SDL3.xcframework" ]; then\n  bash "$PWD/build-sdl3.sh"\nfi\n\nxcodegen generate --spec project.yml

# Xcode's DerivedData is persistent across runs. ccache is optional and is
# enabled through compiler wrapper executables generated locally (not checked in).
if command -v ccache >/dev/null 2>&1; then
  export CCACHE_DIR="$PWD/build/ccache"
  export CCACHE_BASEDIR="$(cd .. && pwd)"
  export CCACHE_MAXSIZE="${CCACHE_MAXSIZE:-8G}"
  export CCACHE_COMPILERCHECK=content
  export CCACHE_CPP2=true
  mkdir -p "$PWD/build/cache-tools"
  cat > "$PWD/build/cache-tools/ccache-clang" <<'WRAP'
#!/bin/sh
exec ccache clang "$@"
WRAP
  cat > "$PWD/build/cache-tools/ccache-clang++" <<'WRAP'
#!/bin/sh
exec ccache clang++ "$@"
WRAP
  chmod +x "$PWD/build/cache-tools/ccache-clang" "$PWD/build/cache-tools/ccache-clang++"
  xcodebuild -project KleptonIOS.xcodeproj -scheme KleptonIOS \
    -destination "$DESTINATION" -derivedDataPath "$DERIVED_DATA" \
    CC="$PWD/build/cache-tools/ccache-clang" \
    CXX="$PWD/build/cache-tools/ccache-clang++" \
    CODE_SIGNING_ALLOWED=NO build
  ccache --show-stats
else
  echo "[cache] ccache not installed; Xcode DerivedData incremental cache remains enabled"
  xcodebuild -project KleptonIOS.xcodeproj -scheme KleptonIOS \
    -destination "$DESTINATION" -derivedDataPath "$DERIVED_DATA" \
    CODE_SIGNING_ALLOWED=NO build
fi
