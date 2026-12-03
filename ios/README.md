# PopinVR iOS platform layer

This is the iPhone platform layer for PopinVR. It is deliberately separate
from `visionos/`: iOS must not compile against Compositor Services or
visionOS-only ARKit providers.

## Current tracking implementation

- ARKit world tracking supplies the phone camera's 6DoF pose.
- Apple Vision detects up to two hands and returns 21 image landmarks per hand.
- `OLFXVisionHandSolver` reconstructs the OpenXR 26-joint layout from those
  landmarks. It uses camera intrinsics, several palm-span measurements, and
  fixed bone lengths to keep the fingers anatomically constrained.
- Temporal smoothing limits wrist jumps and stabilizes the selected 3D ray
  solution across frames.
- No external hand model or MediaPipe package is required.
- LiDAR scene depth is an optional correction and is disabled by default.
  The iPhone 16e path therefore does not depend on Scene Depth.

## Hand-depth contract

Vision provides normalized 2D image points and confidence values. The solver
estimates wrist distance from multiple known palm spans and the camera focal
length, then places each finger joint on its image ray at a fixed bone length.
This gives an approximate metric hand pose; it is not a direct depth sensor
measurement. When supported LiDAR depth is explicitly enabled, a nearby valid
depth sample may correct the estimate.

The solver returns 26 joints in OpenXR order:

- 0: palm
- 1: wrist
- 2–5: thumb
- 6–10: index
- 11–15: middle
- 16–20: ring
- 21–25: little finger

Each joint includes an ARKit-world position, orientation, radius, and confidence.
The existing 21-landmark preview API is also populated for the hand visualizer.

## Build

Build the iPhone preview on a Mac with Xcode and XcodeGen:

```sh
cd ios
brew install xcodegen
bash build_app.sh
```

This produces an unsigned IPA at `ios/build/PopinVR-unsigned.ipa`; it must be
signed with your own iOS signing workflow before installation. The preview is
an engineering build, not yet a finished headset runtime: lens calibration,
full MR presentation, and game-facing 26-joint delivery still require
device-side validation and runtime integration.

From the repository root, the guest runtime gates are:

```sh
make ios-device
make build/klepton-ld
KLEPTON_TARGET=<target-name> make ios-guest
```

This compiles and links the shared Klepton shipping runtime against the
iPhoneOS SDK. It is a compile/link gate, not proof that guest code can execute
on a physical iPhone.

For the Swift tracking package:

```sh
cd ios
xcodebuild -scheme PopinVRTracking -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
```

## Main runtime architecture

| Layer | iOS implementation |
|---|---|
| Head pose / tracking origin | ARKit world tracking |
| Hand detection | Apple Vision, 21 landmarks per hand |
| Hand reconstruction | OLFX-style ray + bone-length solver, 26 OpenXR joints |
| Absolute hand depth | Geometric estimate; optional LiDAR correction |
| Stereo display | MetalKit / Metal, side-by-side eye viewports |
| Lens correction | Metal post-process pass, per-eye calibration |
| MR background | ARKit camera frames composited by Metal |
| Android guest ABI | Existing Klepton JNI / Bionic / NDK compatibility layer |
| Quest XR ABI | Existing OVRPlugin and OpenXR replacement layers |
| Guest loader | Shared Klepton ELF image loader; iOS execution policy remains a separate validation gate |

The current upstream Klepton app frontend uses Compositor Services on visionOS.
That frontend cannot simply be compiled for iOS. PopinVR uses a dedicated iOS
frontend while reusing platform-neutral runtime and XR compatibility code.

## Remaining milestones

1. Connect the 26-joint samples to the game-facing OpenXR/OVR input ABI.
2. Validate hand identity, orientation, scale, and latency on a physical iPhone.
3. Add lens distortion/IPD calibration and a passthrough MR mode.
4. Prove a small Android ARM64 guest can boot inside the iOS app before trying
   large Quest titles.
5. Validate frame rate, thermals, memory use, and tracking stability on iPhone 16e.
