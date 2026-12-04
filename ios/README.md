# Klepton iOS frontend (early port)

This target is an iPhone/iOS host for the existing Klepton C runtime. It is intentionally separate from `visionos/`: Compositor Services, `WorldTrackingProvider`, and visionOS-only controller APIs must not leak into the iOS target.

## Current implementation scope

- SDL3 is the application/window/rendering host. It uses SDL's standard iOS entry point plus `SDL_SetiOSAnimationCallback`; it does not transplant the desktop `kl_view.c` event loop into UIKit.
- SDL3 owns the iOS application entry point, fullscreen window, event queue, and animation callback. The normal view intentionally draws no hand landmarks or persistent HUD; diagnostics belong on a loading screen or behind an explicit debug action.
- ARKit `ARSession` supplies world-space head position and orientation (6DoF); each ARFrame pose is forwarded to the C runtime bridge with its monotonic timestamp.
- Vision `VNDetectHumanHandPoseRequest` recognizes up to two hands and their 21 joints. Inference is capped at 15 Hz, only one request may be in flight, and background processing is requested. Timestamp-based speed-adaptive low-pass smoothing reduces jitter while increasing responsiveness during fast movement.
- Vision's 2D landmarks are unprojected with camera intrinsics. Palm apparent width supplies a changing depth estimate; this is still an optical scale prior, not measured metric depth, and does not require Scene Depth.
- GameController discovers Joy-Con/controllers and routes buttons, triggers, sticks, and optional motion independently from optical hand tracking. Controller IMU orientation overrides the optical palm orientation only when available; without IMU, Vision supplies orientation when a hand is visible. No fake quaternion is generated.
- On iOS Simulator, synthetic hands are available; touch moves them and Q/W/A/S inject controller buttons for the two hands.
- An SDL3 xcframework bootstrap script builds device and simulator slices and keeps the framework under `ios/build/`.

## Important boundaries

1. Vision hand pose returns 2D image-space joints. The 3D positions are estimated using camera intrinsics and apparent palm scale. Absolute depth and hand orientation still need physical-device calibration.
2. The current runtime's public OVRPlugin seam accepts head pose, Touch-controller pose, and controller inputs, but does not expose a hand-skeleton/finger-joint injection API in `runtime/xr/kl_ovrp.h`. Finger joints are retained in the iOS input model; a guest-facing skeletal-hand ABI still needs to be added and mapped to the specific OVRPlugin hand APIs required by the target game.
3. The SDL3 host is a real iOS SDL entry point/window/event loop, but the current visible frame is only a neutral clear. Guest 3D rendering and guest eye-texture presentation still require the iOS runtime + compositor integration.
4. The runtime bridge is guarded by `KL_ENABLE_RUNTIME=0`; an iOS-built Klepton runtime and ANGLE integration are still required before guest boot is operational.
5. SDL's `SDL_MAIN_USE_CALLBACKS` path is intentionally not used here. An open SDL issue documents an iOS black-screen report in that mode outside the Xcode debugger; the SDL iOS guide documents `SDL_SetiOSAnimationCallback` for yielding to the iOS run loop.

## Build

On macOS with Xcode and XcodeGen:

```sh
cd ios
bash build-sim.sh
```

The first run clones SDL3 and builds an iOS device + simulator xcframework. Later runs reuse that framework, persistent DerivedData, and optional ccache. To force a clean SDL framework rebuild, remove `ios/build/SDL`, `ios/build/SDLDerivedData`, and `ios/build/SDL3.xcframework`.

## Simulator

The simulator starts with synthetic hand tracking. Drag on the SDL view to move the hands. Press Q/W for the left controller's X/Y buttons and A/S for the right controller's A/B buttons. These controls do not require a camera, IMU, or physical controller.

## Runtime enablement

The default project builds the frontend with `KL_ENABLE_RUNTIME=0`. After an iOS-compatible Klepton runtime framework exists, set `KL_ENABLE_RUNTIME=1`, add the framework to the project, and stage the runtime assets. Runtime boot is deliberately not attempted against an unbuilt visionOS binary.
