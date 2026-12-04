# iOS port status

This branch is a first implementation pass, not a claim that the complete runtime has already built or launched a game on iOS.

| Area | Implemented in this branch | Still required |
|---|---|---|
| ARKit head tracking | ARSession world tracking and pose publication | iOS SDK compile and physical-device coordinate validation |
| Hand/finger recognition | Vision 21-landmark recognition, estimated 3D joint positions, palm-frame approximation | Better calibration/depth; guest-facing OVRPlugin hand skeleton ABI |
| Joy-Con/controller | GameController discovery, left/right routing, buttons, triggers, sticks, optional GCMotion | Physical Joy-Con pairing test, per-controller mapping calibration |
| No-IMU fallback | Buttons/sticks remain live; optical wrist pose supplies controller position/orientation when visible; no fake IMU quaternion | Validate on controllers with no motion profile |
| Simulator | Head/hand sliders, generated 21-joint hand skeleton, simulated buttons | UI automation / input-recording tests |
| SBS viewer | MetalKit SBS test pattern | Verify optics/projection and connect guest textures |
| Existing Metal compositor | Optional bridge to `kl_view_mtl.m` via CAMetalLayer and CADisplayLink | iOS SDK compile, ANGLE device/texture provider validation |
| C runtime boot | Optional bridge to `kl_app_configure`, `kl_app_boot`, `kl_app_guest_start` | Build and link an iOS `RUNTIME_SHIP` framework |
| SDL3 | SDL3 iOS callback entry point, fullscreen monoscopic diagnostic renderer, Vision landmark overlay | Build/link the SDL3 xcframework, validate iOS lifecycle and renderer on device; guest eye texture is not connected |

## Hand tracking caveat

The existing `runtime/xr/kl_ovrp.c` explicitly refuses `ovrp_GetSkeleton2`, `ovrp_GetHandState`, and related hand-skeleton calls because the exact guest ABI/layout is not known. This iOS frontend now recognizes and retains the finger joints, but a game will not receive a true OVRPlugin 64-bone hand skeleton until that ABI is recovered and implemented. The bridge currently maps optical wrist pose to the Touch-node pose seam and keeps controller buttons on a separate input seam.

## Simulator-first verification sequence

1. Generate the Xcode project with XcodeGen.
2. Build for iOS Simulator using the persistent DerivedData path.
3. Verify head/hand sliders and both controller button streams.
4. Verify that disabling controller simulation leaves optical hand tracking enabled, and vice versa.
5. Only then enable the runtime bridge and link an iOS-built runtime + ANGLE.
