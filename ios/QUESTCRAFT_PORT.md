# QuestCraft on iPhone — port plan

## Selected first guest

The first integrated game target is **QuestCraft / Minecraft: Java Edition**, not Beat Saber.

This is a source/runtime integration target. The QuestCraft Android APK is not a self-contained native game payload that can simply be relinked as an iOS app.

## What the Android project contains

QuestCraft is built around:
- Pojlib, the Minecraft Java launcher core.
- An Android-hosted OpenJDK/JRE and a JNI-based JVM launcher.
- LWJGL and its Android-specific native libraries / renderer bridge.
- A Unity Android wrapper and Android Activity lifecycle/input integration.
- Vivecraft / QuestCraft VR behavior and controller mapping.

The current Pojlib branch uses Android APIs such as `Activity`, `Context`, `android.system.Os`, Android logging and Android native library loading. Its native launcher expects Android ELF libraries and a Linux/Android JVM. Those pieces cannot be embedded unchanged into an iOS bundle.

## AVP Play reference

Use AVP Play's architecture as a reference, not its visionOS build output:
- Pin a source revision for each game/runtime recipe.
- Build game-specific parts ahead of time on a macOS CI runner.
- Cache intermediate downloads and build products.
- Validate outputs and checksums before packaging.
- Embed executable code as signed-at-build-time iOS frameworks; keep writable game data in the app container.
- Keep a clear distinction between the launcher, the game payload and the XR host.

AVP Play's Minecraft recipe uses a dedicated Vivecraft/Minecraft builder and produces a native visionOS payload. It is not the QuestCraft APK, and its visionOS binaries are not iOS-compatible as-is.

## iOS architecture to implement

1. **iOS host** — keep the existing SwiftUI + Metal + ARKit/Vision + GameController host. The host owns lifecycle, display, permissions, storage and input.
2. **QuestCraft compatibility layer** — port the Pojlib launcher services behind platform-neutral interfaces. Replace Android Activity/Context, Android filesystem/environment, logcat and Android input with iOS host services.
3. **Java execution** — establish an iOS-compatible execution strategy. A normal Android OpenJDK/JVM build cannot be copied over. Evaluate an interpreter-only JVM port versus an ahead-of-time native build; do not assume desktop/visionOS GraalVM outputs are iOS-ready.
4. **LWJGL/native dependencies** — rebuild required native components for arm64 iOS and replace Android EGL/GLFW/OpenXR assumptions with the iOS Metal/ANGLE and Klepton XR bridges. Android `.so` files must not be loaded from Documents.
5. **Vivecraft input/XR** — map head pose, hand pose, finger gestures and Joy-Con/GameController input into the game-facing controller model. Keep hand tracking and physical controllers as independent sources.
6. **Game data** — install Minecraft version assets, libraries, mods and worlds into the app's writable container. Account sign-in must use the official flow; do not bundle game content, account tokens or private user data.
7. **Packaging** — embed the compiled runtime and native frameworks in the app at build time. The app may import user-owned data archives, but importing the QuestCraft APK alone is not a launch path.

## First milestones

- M0: green iOS runtime build and app bundle.
- M1: platform-neutral Pojlib launcher core compiles without Android framework dependencies.
- M2: iOS-compatible Java execution proof (launch a minimal Java main and JNI smoke test).
- M3: LWJGL window/input/audio bridge proof.
- M4: Vivecraft VR session and controller mapping.
- M5: Minecraft version install, login and world launch.

No milestone is considered complete from compilation alone; runtime/device validation is recorded separately.
