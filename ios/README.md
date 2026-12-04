# Klepton iOS frontend (early port)

This target is an iPhone/iOS host for the existing Klepton C runtime. It is intentionally separate from `visionos/`: Compositor Services, `WorldTrackingProvider`, and visionOS-only controller APIs must not leak into the iOS target.

## Current implementation scope

- ARKit `ARSession` head pose (6DoF) provider.
- Vision hand-pose recognition with a camera-ray/depth-prior 3D estimate. This is **not** a claim of ARKit-quality 3D hand tracking. It is independent of controller input and does not require Scene Depth.
- GameController Joy-Con/controller discovery, button/axis input, and optional motion data.
- Explicit fallback when a controller has no IMU: no fabricated orientation; hand wrist orientation can be associated when available, otherwise pose is marked unavailable while buttons remain usable.
- Simulator controls that inject deterministic head, hand, and controller input without sensors or physical controllers.
- MetalKit SBS preview renderer, initially showing a test pattern. When the runtime is enabled, the view hands its CAMetalLayer to the existing `kl_view_mtl.m` compositor through a display-link bridge; eye texture presentation remains gated on the iOS runtime and ANGLE being linked.
- Optional C bridge to `kl_app_configure`, `kl_app_boot`, `kl_app_guest_start`, and the existing OVRPlugin pose/controller setters.

## Important boundaries

1. Vision hand pose returns 2D image-space joints. This target unprojects them using camera intrinsics and a configurable depth prior. Without depth hardware/data, absolute hand depth is approximate. The code does not silently treat this estimate as measured depth.
2. GameController motion is optional. A controller's buttons and sticks remain active when `controller.motion` is nil.
3. The current runtime's public OVRPlugin seam accepts head pose, Touch-controller pose, and controller inputs, but does not expose a hand-skeleton/finger-joint injection API in `runtime/xr/kl_ovrp.h`. Finger joints are retained in the iOS input model; a guest-facing skeletal-hand ABI still needs to be added and mapped to the specific OVRPlugin hand APIs required by the target game.
4. The SBS Metal renderer validates the stereo layout with a test pattern. The optional `KLiOSViewMtlPort.m` compiles the existing `kl_view_mtl.m` only when `KL_ENABLE_RUNTIME=1`; at that point the CAMetalLayer is handed to `kl_viewmtl_start/present`. The iOS build and eye-texture interop have not yet been validated.
5. `kl_app.c` is compiled into the existing visionOS runtime target today. The bridge is guarded by `KL_ENABLE_RUNTIME`; enabling it requires an iOS-built runtime library and its headers. This branch does not claim that the runtime or ANGLE has already passed an iOS SDK build.

## Build

Use XcodeGen with a recent Xcode that includes an iOS simulator runtime:

```sh
cd ios
xcodegen generate
xcodebuild -project KleptonIOS.xcodeproj -scheme KleptonIOS \
  -destination 'platform=iOS Simulator,name=iPhone 16' \
  -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO build
```

The generated project keeps DerivedData under `ios/build/DerivedData` so incremental Swift/Metal compilation is reused. Do not share this cache with visionOS or device builds.

## Simulator

The app starts in simulator mode automatically when ARKit world tracking is unavailable. Use the debug panel to move the virtual head, move each hand, toggle finger tracking, and inject controller buttons/sticks. This lets UI and input routing be exercised without an IMU or physical controller.

## Runtime enablement

The default project builds the frontend with `KL_ENABLE_RUNTIME=0`. After an iOS-compatible Klepton runtime framework exists, set `KL_ENABLE_RUNTIME=1`, add the framework to the project, and set `KL_RUNTIME_RESOURCES_SUBPATH` / asset staging as appropriate. Runtime boot is deliberately not attempted against an unbuilt visionOS binary.
