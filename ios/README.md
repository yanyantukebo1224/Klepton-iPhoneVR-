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
full MR presentation, actual guest boot, and device-side tracking validation
remain outstanding.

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
| Lens correction | Planned Metal post-process pass and per-eye calibration |
| MR background | Planned ARKit camera-frame composition |
| Android guest ABI | Existing Klepton JNI / Bionic / NDK compatibility layer |
| Quest XR ABI | Existing OVRPlugin and OpenXR replacement layers |
| Guest loader | Shared Klepton ELF image loader; iOS execution policy remains a separate validation gate |

The current upstream Klepton app frontend uses Compositor Services on visionOS.
That frontend cannot simply be compiled for iOS. PopinVR uses a dedicated iOS
frontend while reusing platform-neutral runtime and XR compatibility code.

## iPhone VR display and runtime bindings

The iOS app now has a native Metal side-by-side display path. Each eye uses
its own ARKit head transform and IPD offset. When Klepton has a live eye
swapchain, the renderer samples the actual guest MTLTexture registered through
`kl_glfb_eye_mtl_texture`; before the first guest frame it shows a procedural
stereo grid so a black screen is distinguishable from a missing game frame.

The ANGLE Metal eye-texture provider allocates textures on ANGLE's own
`MTLDevice` (not an unrelated default device), preserving the
`EGL_METAL_TEXTURE_ANGLE` interop contract. Vulkan eye images continue to use
the runtime's direct Metal texture registration path. This is the display
transport foundation; optical lens distortion calibration, late-latching /
timewarp on the iPhone display, and passthrough composition remain separate
milestones.

### VR-mode controls

- VR mode starts ARKit tracking when the viewer is opened.
- No FPS, startup text, or diagnostic overlay is shown during normal viewing.
- A three-finger tap toggles the debug HUD. It contains tracking state, hand
  count, joint count, and an exit button. A second three-finger tap hides it.

### OVRPlugin and OpenXR input contract

The Swift frontend publishes head pose through `kl_ovrp_set_head_pose`.
Vision hand data is sent as 26 joints per hand through the new
`kl_ovrp_set_hand_skeleton` seam. Physical controller poses and button/axis
state remain a separate OVRPlugin Touch-node channel; hand landmarks do not
overwrite a Joy-Con/controller pose.

The iOS OpenXR runtime advertises `XR_EXT_hand_tracking` and implements
`xrCreateHandTrackerEXT`, `xrDestroyHandTrackerEXT`, and
`xrLocateHandJointsEXT`. It returns the default 26-joint layout in the
requested reference space. Joint velocity output is not yet supplied, and
the requested display time is not yet predicted for hand joints.

The OVRPlugin replacement now exposes native hand-tracking enabled state,
legacy `ovrp_GetHandState`, and legacy `ovrp_GetSkeleton` using the measured
Vision skeleton. The newer `GetHandState2` / `GetSkeleton2` ABI variants
remain unsupported until their exact layouts are verified. Joy-Con/GameController
pose and button state use a separate Touch-node input path, with motion
orientation calibrated against the tracked wrist position.

## Remaining milestones

1. Complete a successful Xcode/CI build and resolve any platform-specific
   compiler or linker errors.
2. Validate the Metal guest-eye path with an actual ANGLE/MoltenVK guest frame.
3. Verify OVRPlugin hand state/skeleton and OpenXR hand joints in real Unity and
   OpenXR titles, including confidence, scale, and tracking-loss transitions.
4. Validate Joy-Con L/R discovery, independent motion, buttons, triggers,
   thumbsticks, and hand/controller coexistence.
5. Add calibrated lens distortion, IPD adjustment, and passthrough MR.
6. Prove the Android ARM64 guest loader and boot path on a physical iPhone.
7. Measure frame rate, thermals, memory use, and tracking latency on iPhone 16e.
