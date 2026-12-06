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

## Revised implementation decision: Amethyst iOS + Vivecraft

Do not try to execute the QuestCraft Android APK as the Java runtime. The more direct iOS route is to reuse the proven iOS Minecraft Java stack and make Klepton the XR host.

### Runtime base

Use [AngelAuraMC/Amethyst-iOS](https://github.com/AngelAuraMC/Amethyst-iOS) as the primary reference/base for:
- iOS-native Java launcher and game-version installation flow.
- iOS-built Azul Zulu JREs (its Makefile defines Java 8, 17, 21 and 25 runtime packaging).
- LWJGL compatibility classes and the native OpenGL/Metal translation stack.
- Minecraft libraries/assets/classpath construction and account flow.

**Upstream validation warning:** the inspected `main` revision was `f98c4133c72d39e06ceac42b57cc4477c52105fc`; its commit message explicitly says that revision will fail to build. Therefore, do not blindly pin that revision as a working dependency. First identify and build a known-good revision in macOS CI, then pin it in Klepton. Amethyst is an established iOS Minecraft implementation/reference, but its current upstream HEAD is not proof of a green build.

The current upstream repository is GPL-3.0. Before copying or linking code, preserve its license and notices and check the licenses of each bundled dependency. Prefer a pinned source dependency/build artifact over copying arbitrary files into Klepton.

### Game target

Use Minecraft Java Edition + a matching **Vivecraft** build as the first VR game. QuestCraft's user-facing goal is retained, but the Android Unity/QCXR wrapper is not the iOS launch mechanism.

- Select a Minecraft version supported by both the selected Amethyst JRE and a matching Vivecraft release.
- Install the user's own Minecraft game files through the normal launcher/account flow.
- Install the matching Vivecraft mod into that profile.
- Prefer the QuestCraft/Vivecraft fork's OpenXR provider as the first integration target, then replace its Android OpenXR loader/native calls with Klepton's iOS OpenXR loader and host bridge.
- Do not assume the stock Vivecraft mod is a drop-in OpenXR client: the official Vivecraft setup is documented around SteamVR/OpenVR. If using stock Vivecraft instead of the QuestCraft fork, an OpenVR compatibility shim or a provider port is required.
- Keep the Java-side VR action model; map head pose, hand pose, grip/trigger, buttons and haptics from Klepton's ARKit/Vision/GameController input providers.
- Keep rendering on the Amethyst-compatible LWJGL/Metal translation path initially. Do not assume Quest OpenXR Android binaries or Unity OVRPlugin binaries can be reused on iOS.

### Integration stages

- J1: pin Amethyst source revision, record GPL/dependency notices, and build its iOS Java/LWJGL artifacts in CI.
- J2: embed the JRE and launcher/native frameworks in Klepton's signed app bundle; add a Minecraft Java profile and a visible install/launch state machine.
- J3: launch a vanilla Java Edition profile and verify input, audio and frame presentation on an actual iPhone.
- J4: install a matching Vivecraft mod and verify the Java-side OpenXR provider can enumerate Klepton's runtime.
- J5: connect Vivecraft actions to Klepton's 6DoF head/hand/controller data and render both eyes through the existing Metal compositor.
- J6: test a world session, recentering, pause/resume and clean shutdown.

**Important:** Amethyst's README documents JIT as a performance requirement for usable gameplay on iOS. A successful compile or an embedded JRE does not prove a supported device can execute Minecraft at usable speed. The deployment/signing path must be validated on the target iPhone before promising a runnable build.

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
