#!/usr/bin/env bash
# Translate the selected Android arm64 guest into signed-at-app-build iOS frameworks.
# Translation is a build-time operation: never copy raw ELF into the iOS executable bundle.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

OUT="${KLEPTON_GUEST_FRAMEWORKS:-$ROOT/ios/build/GuestFrameworks}"
TMP="$ROOT/ios/build/guest-source"
SOURCE="${KLEPTON_GUEST_DIR:-}"
TARGET="${KLEPTON_TARGET:-beatsaber}"

# Resolve target metadata from the same source used by kl_app.c and the host gates.
TARGET_META="$(python3 - "$TARGET" <<'PY'
import runpy, sys
targets = runpy.run_path("visionos/targets.py")["TARGETS"]
name = sys.argv[1]
if name not in targets:
    print("unknown KLEPTON_TARGET: " + name, file=sys.stderr)
    print("available: " + ", ".join(sorted(targets)), file=sys.stderr)
    raise SystemExit(2)
row = targets[name]
print(row["entry"] + "\t" + row["kind"] + "\t" + row["tree"] + "\t" + row["apk"])
PY
)"
IFS=$'\t' read -r ENTRY KIND TREE APK <<< "$TARGET_META"
[[ -n "$ENTRY" && -n "$KIND" ]] || { echo "!! target metadata is incomplete for $TARGET" >&2; exit 2; }

if [[ -z "$SOURCE" && -n "${KLEPTON_APK:-}" ]]; then
  command -v unzip >/dev/null || { echo "!! unzip is required to read KLEPTON_APK" >&2; exit 2; }
  [[ -f "$KLEPTON_APK" ]] || { echo "!! APK not found: $KLEPTON_APK" >&2; exit 2; }
  rm -rf "$TMP"
  mkdir -p "$TMP"
  unzip -q "$KLEPTON_APK" 'lib/arm64-v8a/*.so' -d "$TMP"
  SOURCE="$TMP/lib/arm64-v8a"
fi

if [[ -z "$SOURCE" ]]; then
  # A host-only/UI CI build is valid, but it must be explicitly represented as
  # an empty manifest so the app disables Boot instead of guessing that a guest
  # exists. Release/game builds should supply KLEPTON_APK or KLEPTON_GUEST_DIR.
  rm -rf "$OUT"
  mkdir -p "$OUT"
  python3 - "$MANIFEST" "$TARGET" "$ENTRY" "$KIND" "$TREE" "$APK" <<'PY'
import json, sys
path, target, entry, kind, tree, apk = sys.argv[1:]
with open(path, "w") as f:
    json.dump({
        "target": target, "entry": entry, "kind": kind, "tree": tree,
        "apk": apk, "platform": "ios", "minimumOS": "17.0",
        "libraries": []
    }, f, indent=2)
    f.write("\\n")
PY
  echo "[ios-guest] no guest supplied; emitted an empty manifest (Boot remains disabled)"
  exit 0
fi

if [[ -d "$SOURCE/lib/arm64-v8a" ]]; then
  SOURCE="$SOURCE/lib/arm64-v8a"
elif [[ -d "$SOURCE/arm64-v8a" ]]; then
  SOURCE="$SOURCE/arm64-v8a"
fi
[[ -d "$SOURCE" ]] || { echo "!! guest library directory not found: $SOURCE" >&2; exit 2; }

# Reuse Makefile's ELF-aware discovery and its replacement/exclusion lists.
# This avoids translating data files named *.so or bundling OVRPlugin libraries
# that Klepton replaces with its own implementation.
LIB_NAMES="$(make -s guestlibs-list LIBS="$SOURCE")"
read -r -a LIBS <<< "$LIB_NAMES"
(("${#LIBS[@]}" > 0)) || { echo "!! no translatable ELF libraries found in $SOURCE" >&2; exit 2; }

ENTRY_FOUND=0
for name in "${LIBS[@]}"; do
  [[ "$name" == "$ENTRY" ]] && ENTRY_FOUND=1
done
if [[ "$ENTRY_FOUND" -ne 1 ]]; then
  echo "!! target '$TARGET' expects $ENTRY.so, but it is absent from the translatable ELF set." >&2
  echo "   discovered: ${LIBS[*]}" >&2
  exit 3
fi

make build/klepton-ld
rm -rf "$OUT"
mkdir -p "$OUT"

MANIFEST="$OUT/GuestRuntimeManifest.json"
printf '{\n  "target": "%s",\n  "entry": "%s",\n  "kind": "%s",\n  "tree": "%s",\n  "apk": "%s",\n  "platform": "ios",\n  "minimumOS": "17.0",\n  "libraries": [\n' \
  "$TARGET" "$ENTRY" "$KIND" "$TREE" "$APK" > "$MANIFEST"

for i in "${!LIBS[@]}"; do
  NAME="${LIBS[$i]}"
  SO="$SOURCE/$NAME.so"
  [[ -f "$SO" ]] || { echo "!! discovered library disappeared: $SO" >&2; exit 4; }
  MAGIC="$(od -An -tx1 -N4 "$SO" | tr -d ' \n')"
  [[ "$MAGIC" == "7f454c46" ]] || { echo "!! refusing non-ELF input: $SO" >&2; exit 4; }

  # klepton-ld's framework lookup maps '+' to 'x' when resolving executable names.
  FWNAME="${NAME//+/x}"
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
  printf '    %s{"elf": "%s.so", "framework": "%s.framework", "sha256": "%s"}\n' \
    "$SEP" "$NAME" "$FWNAME" "$HASH" >> "$MANIFEST"
  printf '  [ios-guest] %-30s -> %s.framework\n' "$NAME.so" "$FWNAME"
done

printf '  ]\n}\n' >> "$MANIFEST"
plutil -lint "$MANIFEST" >/dev/null 2>&1 || python3 -m json.tool "$MANIFEST" >/dev/null
echo "[ios-guest] target=$TARGET entry=$ENTRY kind=$KIND"
echo "[ios-guest] translated ${#LIBS[@]} ELF libraries into $OUT"
