#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

ROOT="$(cd .. && pwd)"
DERIVED_DATA="${DERIVED_DATA:-$PWD/build/DeviceDerivedData}"
CONFIGURATION="${CONFIGURATION:-Release}"
PRODUCT_NAME="KleptonIOS"
APP_PATH="$DERIVED_DATA/Build/Products/$CONFIGURATION-iphoneos/$PRODUCT_NAME.app"
IPA_DIR="$PWD/build/ipa"
IPA_PATH="$IPA_DIR/KleptonIOS-unsigned.ipa"

mkdir -p "$DERIVED_DATA" "$IPA_DIR"

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "xcodegen is required: brew install xcodegen" >&2
  exit 2
fi
if ! xcodebuild -version >/dev/null 2>&1; then
  echo "Xcode command line tools are required." >&2
  exit 2
fi

# The app, build scripts and native runtime must agree on every target's
# APK/tree/entry/OBB metadata. Catch drift before producing an installable IPA.
python3 -c 'import ast, pathlib; ast.parse(pathlib.Path(sys.argv[1]).read_text())' "$ROOT/visionos/targets.py" 2>/dev/null || \
  python3 -c 'import ast, pathlib, sys; ast.parse(pathlib.Path(sys.argv[1]).read_text())' "$ROOT/visionos/targets.py"
python3 "$ROOT/visionos/targets.py" --c-table > "$PWD/build/kl_target_table.generated.h"
if ! cmp -s "$ROOT/runtime/kl_target_table.h" "$PWD/build/kl_target_table.generated.h"; then
  echo "Runtime target table is stale; regenerate it with: make targets" >&2
  diff -u "$ROOT/runtime/kl_target_table.h" "$PWD/build/kl_target_table.generated.h" >&2 || true
  exit 4
fi

# Build both SDL3 slices once; the iOS project links the device slice here.
if [ ! -d "$PWD/build/SDL3.xcframework" ]; then
  bash "$PWD/build-sdl3.sh"
fi

# Build the iOS host runtime and, when supplied, translate every arm64 guest
# library into an iOS 17 Mach-O framework. Raw Android ELF files are never
# copied into the executable bundle.
bash "$PWD/build-runtime.sh"
bash "$PWD/build-guest.sh"

# XcodeGen needs explicit framework embed phases so Xcode signs each translated
# guest image as nested code before signing the containing app.
PROJECT_SPEC="$PWD/project.generated.yml"
python3 - "$PROJECT_SPEC" <<'PY'
from pathlib import Path
import sys

spec = Path("project.yml").read_text()
frameworks = sorted(Path("build/GuestFrameworks").glob("*.framework"))
anchor = "      - framework: build/KleptonRuntime.framework\n        embed: true\n"
if anchor not in spec:
    raise SystemExit("project.yml is missing the KleptonRuntime framework dependency")
extra = "".join(
    f"      - framework: build/GuestFrameworks/{fw.name}\n        embed: true\n"
    for fw in frameworks
)
Path(sys.argv[1]).write_text(spec.replace(anchor, anchor + extra))
print(f"[ios-build] embedding {len(frameworks)} translated guest frameworks")
PY
trap 'rm -f "$PROJECT_SPEC"' EXIT
xcodegen generate --spec "$PROJECT_SPEC"
xcodebuild -project "$PWD/KleptonIOS.xcodeproj" \
  -scheme "$PRODUCT_NAME" \
  -configuration "$CONFIGURATION" \
  -sdk iphoneos \
  -destination "generic/platform=iOS" \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGNING_ALLOWED=NO \
  build

if [ ! -d "$APP_PATH" ]; then
  echo "Expected app product was not produced: $APP_PATH" >&2
  find "$DERIVED_DATA/Build/Products" -maxdepth 3 -name '*.app' -print >&2 || true
  exit 3
fi

rm -rf "$IPA_DIR/Payload"
mkdir -p "$IPA_DIR/Payload"
ditto "$APP_PATH" "$IPA_DIR/Payload/$PRODUCT_NAME.app"
rm -f "$IPA_PATH"
(
  cd "$IPA_DIR"
  /usr/bin/ditto -c -k --sequesterRsrc --keepParent Payload "$IPA_PATH"
)
echo "Unsigned IPA created: $IPA_PATH"
echo "NOTE: This IPA is not installable until it is signed with an Apple Development or Ad Hoc identity and matching provisioning profile."
