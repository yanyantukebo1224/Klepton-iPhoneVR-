# iOS port status

This branch is a first implementation pass, not a claim that the complete runtime has already built or launched a game on iOS.

| Area | Implemented in this branch | Still required |
|---|---|---|
| SDL3 host | SDL3 iOS entry point, fullscreen window, event queue and animation callback; no always-on landmark overlay | Xcode build and physical-device lifecycle/render validation |
| ARKit head tracking | ARSession world tracking; world-space head translation + rotation forwarded to runtime with timestamps | iOS SDK compile and physical-device coordinate validation |
| Hand/finger recognition | Vision 21-joint recognition, 15 Hz single-in-flight inference, adaptive smoothing, palm-scale depth estimate, optical palm orientation, and a C layer deriving 24 OVR legacy-hand bone frames | Physical-device calibration and target-game coordinate/pointer validation |
| Joy-Con/controller | GameController discovery, left/right routing, buttons, triggers, sticks, optional GCMotion | Physical Joy-Con pairing test and mapping calibration |
| No-IMU fallback | Optical wrist position/palm orientation when visible; controller buttons/sticks remain separate | Validate with physical controllers lacking motion sensors |
| Simulator | Synthetic hands, touch-driven hand movement, Q/W/A/S controller button injection | UI automation and recorded-input tests |
| Viewer | SDL3 fullscreen host with neutral default frame and no landmark overlay | Guest 3D scene and eye-texture integration; SBS is out of scope for this stage |
| C runtime boot | Optional bridge to `kl_app_configure`, `kl_app_boot`, `kl_app_guest_start` | Build and link an iOS `RUNTIME_SHIP` framework + ANGLE |
 
## Hand tracking implementation

The OVR hand ABI adapter now implements:
- `ovrp_GetSkeleton` (OVRP 1.44 fixed hand layout)
- `ovrp_GetSkeleton2` (OVRP 1.55 fixed internal buffer)
- `ovrp_GetHandState` (OVRP 1.44 state layout)
- `ovrp_GetHandTrackingEnabled` (reports the Vision provider as enabled)

The native layouts are mirrored from the managed sequential structs: `Bone=36` bytes, `BoneCapsule=32`, `Skeleton=1,484`, `Skeleton2Internal=3,140`, and `HandStateInternal=512`. Compile-time static assertions guard these sizes. The hand skeleton returns 24 hand bones and 19 capsules in the fixed 70-bone/19-capsule Skeleton2 buffer. The parent map follows OVR BoneId ordering; Vision-derived world frames are converted to parent-local rotations, and hand-local X reflection matches the managed hand-skeleton conversion.

HandState now carries root pose, 24 local bone rotations, pinch bitmask/strengths, pointer pose, hand scale, hand/finger confidence, and sample/request timestamps. A canonical open-hand bind skeleton is supplied before the first live hand sample, so GetSkeleton2 does not depend on the camera already seeing a hand.

Remaining limitations: the 3D landmarks still use Vision's optical depth estimate, not metric depth; pointer-ray orientation and left/right coordinate conventions need physical-device validation; newer `GetHandState2`/`GetSkeleton3` variants remain fail-closed until their own ABI is verified. The exact target game's native plugin should still be run through `make ovrpabi LIBS=<game-lib-dir>` when its `libOVRPlugin.so` is available. The runtime bridge is still guarded by `KL_ENABLE_RUNTIME=0`, so this is not yet live in the iOS app.

## SDL lifecycle note

The host uses SDL3's standard iOS main entry point and `SDL_SetiOSAnimationCallback`, returning control to the UIKit run loop between frames. Normal rendering does not draw Vision joints over the game view; diagnostics should be opt-in or limited to loading screens. The alternative `SDL_MAIN_USE_CALLBACKS` mode is avoided because an open SDL issue reports a black-screen failure on physical iOS devices outside the debugger.

## Verification status

No Xcode build, host `make hand_tracking`/`make check`, or physical-device test has been run yet. The ABI layout sizes were independently checked with a native C compile, and compile-time assertions are now in the runtime source; the full project still needs compilation on the supported macOS/Xcode host. The SDL3 xcframework bootstrap and simulator build script are committed.



## Build pipeline added

- `.github/workflows/ios-device.yml` builds the Release iPhoneOS target on a GitHub-hosted macOS runner and uploads an unsigned IPA artifact.
- `ios/build-device.sh` builds SDL3 device/simulator slices, generates the Xcode project, compiles the iPhoneOS app, and packages the app bundle.
- This is a build/packaging pipeline only. The IPA is unsigned and cannot be installed directly. Signing, provisioning, and physical-device installation remain outstanding.
- The iOS target still defines `KL_ENABLE_RUNTIME=0`; guest runtime boot, ANGLE linkage, guest rendering, and actual game launch are not yet enabled or verified.
- The workflow has been committed but has not yet been executed. Its first run is the next verification gate.
