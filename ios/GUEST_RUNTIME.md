# iOS guest runtime build

The iOS app has two distinct payloads:

- `KleptonRuntime.framework`: the host runtime, JNI/Android compatibility layer, XR bridge and bundle entry point.
- Per-library guest frameworks: translated iOS Mach-O images generated from an Android APK's `arm64-v8a/*.so` files.

The app cannot turn an imported APK into executable code inside Documents. iOS code signing and executable-memory restrictions require guest translation during the Mac/Xcode build, then embedding the resulting frameworks inside the signed app.

## Build one native Android guest

Use a game APK you are entitled to use. On a Mac with Xcode command-line tools, `make`, `unzip`, and the repository's build dependencies installed:

```sh
cd Klepton-iPhoneVR-
KLEPTON_TARGET=beatsaber KLEPTON_APK=/absolute/path/to/game.apk ./ios/build-device.sh
```

Alternatively, point at an already-extracted `lib/arm64-v8a` directory:

```sh
KLEPTON_TARGET=beatsaber \
KLEPTON_GUEST_DIR=/absolute/path/to/extracted/lib/arm64-v8a \
./ios/build-device.sh
```

`ios/build-guest.sh` translates every `.so` in that directory with `build/klepton-ld --platform ios`, wraps each image as a framework, and writes `GuestRuntimeManifest.json`. `build-device.sh` adds each generated framework as an Xcode Embed & Sign dependency. The app checks that the selected profile, entry library and manifest all match before enabling Boot.

The translator currently stamps guest images for iOS 17.0, so the app deployment target is iOS 17.0. Do not copy the original ELF `.so` files into the app's executable bundle.

## On-device data staging

Import the matching APK in Library and tap **Stage for [profile]**. The app copies the APK and its `assets/` tree into the runtime's expected Documents layout. Import and stage an OBB separately when the title uses one; the current generic OBB staging path is the Unity-style `android-files/obb` path.

A native translation alone is not enough: the guest also needs its matching APK/assets/OBB, all transitive native libraries, and a compatible engine/XR path.

## QuestCraft status

QuestCraft is not one of the native targets in `runtime/kl_target_table.h`. Its QCXR APK is an Android launcher around Pojlib, an Android Java/JNI service layer, an Android OpenJDK/JRE, and LWJGL. Translating its `.so` files alone cannot port that Java/Android stack. The iOS Java runtime, Pojlib host replacements, JNI integration, LWJGL window/input/audio layer and Vivecraft XR bridge remain a separate port. The app deliberately refuses to stage QCXR/QuestCraft APKs as if they were native guests.