#!/usr/bin/env bash
# Translate one Android arm64 APK's native libraries into iOS Mach-O frameworks.
# This is a BUILD-TIME operation; iOS must not generate executable code from APKs.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

OUT="\${KLEPTON_GUEST_FRAMEWORKS:-$ROOT/ios/build/GuestFrameworks}"
TMP="$ROOT/ios/build/guest-source"
SOURCE="\${KLEPTON_GUEST_DIR:-}"

if [[ -z "$SOURCE" && -n "\${KLEPTON_APK:-}" ]]; then
  command -v unzip >/dev/null || { echo "!! unzip is required to read KLEPTON_APK" >&2; exit 2; }
  rm -rf "$TMP"
  mkdir -p "$TMP"
  unzip -q "$KLEPTON_APK" 'lib/arm64-v8a/*.so' -d "$TMP"
  SOURCE="$TMP/lib/arm64-v8a"
fi

if [[ -z "$SOURCE" ]]; then
  rm -rf "$OUT"
  mkdir -p "$OUT"
  printf '{\n  "target": "%s",\n  "platform": "ios",\n  "minimumOS": "17.0",\n  "libraries": []\n}\n' "${KLEPTON_TARGET:-beatsaber}" > "$OUT/GuestRuntimeManifest.json"
  echo "[ios-guest] no KLEPTON_APK or KLEPTON_GUEST_DIR supplied; app will build without a guest payload"
  exit 0
fi

if [[ -d "$SOURCE/lib/arm64-v8a" ]]; then
  SOURCE="$SOURCE/lib/arm64-v8a"
elif [[ -d "$SOURCE/arm64-v8a" ]]; then
  SOURCE="$SOURCE/arm64-v8a"
fi
[[ -d "$SOURCE" ]] || { echo "!! guest library directory not found: $SOURCE" >&2; exit 2; }

shopt -s nullglob
LIBS=("$SOURCE"/*.so)
((\${#LIBS[@]} > 0)) || { echo "!! no arm64-v8a .so files found in $SOURCE" >&2; exit 2; }

make build/klepton-ld
rm -rf "$OUT"
mkdir -p "$OUT"

MANIFEST="$OUT/GuestRuntimeManifest.json"
printf '{\n  "target": "%s",\n  "platform": "ios",\n  "minimumOS": "17.0",\n  "libraries": [\n' "\${KLEPTON_TARGET:-beatsaber}" > "$MANIFEST"

for i in "\${!LIBS[@]}"; do
  SO="\${LIBS[$i]}"
  NAME="$(basename "$SO" .so)"
  # Loader maps '+' to 'x' when resolving framework executable names.
  FWNAME="\${NAME//+/x}"
  IDNAME="$(printf '%s' "$NAME" | tr -c 'A-Za-z0-9.-' '-')"
  FW="$OUT/$FWNAME.framework"
  mkdir -p "$FW"

  "$ROOT/build/klepton-ld" "$SO" -o "$FW/$FWNAME" --platform ios \
    --install-name "@rpath/$FWNAME.framework/$FWNAME" --quiet

  cat > "$FW/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleExecutable</key><string>$FWNAME</string>
  <key>CFBundleIdentifier</key><string>dev.klepton.guest.$IDNAME</string>
  <key>CFBundleName</key><string>$FWNAME</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>MinimumOSVersion</key><string>17.0</string>
</dict></plist>
PLIST

  HASH="$(shasum -a 256 "$SO" | awk '{print $1}')"
  SEP=""
  [[ "$i" -eq 0 ]] || SEP=","
  printf '    %s{"elf": "%s", "framework": "%s.framework", "sha256": "%s"}\n' \
    "$SEP" "$(basename "$SO")" "$FWNAME" "$HASH" >> "$MANIFEST"
  printf '  [ios-guest] %-30s -> %s.framework\n' "$(basename "$SO")" "$FWNAME"
done

printf '  ]\n}\n' >> "$MANIFEST"
echo "[ios-guest] translated \${#LIBS[@]} arm64 libraries into $OUT"
