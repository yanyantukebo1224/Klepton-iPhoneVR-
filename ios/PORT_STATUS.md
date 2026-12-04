# iOS port status

This branch is a first implementation pass, not a claim that the complete runtime has already built or launched a game on iOS.

| Area | Implemented in this branch | Still required |
|---|---|---|
| SDL3 host | SDL3 iOS entry point, fullscreen window, event queue and animation callback; no always-on landmark overlay | Xcode build and physical-device lifecycle/render validation |
| ARKit head tracking | ARSession world tracking; world-space head translation + rotation forwarded to runtime with timestamps | iOS SDK compile and physical-device coordinate validation |
| Hand/finger recognition | Vision 21-joint recognition, 15 Hz single-in-flight inference, adaptive timestamp-based smoothing, palm-scale depth estimate, optical palm orientation, and a backend-neutral C hand layer deriving 24 world-space segment frames | Physical-device calibration; convert world frames into the target OVRPlugin revision's local bone rotations and wire the ABI adapter |
| Joy-Con/controller | GameController discovery, left/right routing, buttons, triggers, sticks, optional GCMotion | Physical Joy-Con pairing test and mapping calibration |
| No-IMU fallback | Optical wrist position/palm orientation when visible; controller buttons/sticks remain separate | Validate with physical controllers lacking motion sensors |
| Simulator | Synthetic hands, touch-driven hand movement, Q/W/A/S controller button injection | UI automation and recorded-input tests |
| Viewer | SDL3 fullscreen host with neutral default frame and no landmark overlay | Guest 3D scene and eye-texture integration; SBS is out of scope for this stage |
| C runtime boot | Optional bridge to `kl_app_configure`, `kl_app_boot`, `kl_app_guest_start` | Build and link an iOS `RUNTIME_SHIP` framework + ANGLE |
 
## Hand tracking caveat

The existing `runtime/xr/kl_ovrp.c` still refuses `ovrp_GetSkeleton2`, `ovrp_GetHandState`, and related hand-skeleton calls. A new backend-neutral layer now accepts Vision's canonical 21 landmarks, retains confidence/timestamps, derives a palm frame and 24 world-space legacy-hand segment frames, and calculates provisional pinch strengths. It is connected through the iOS bridge; the bridge's runtime path remains inactive while `KL_ENABLE_RUNTIME=0`.

The ABI investigation has narrowed the target shape: Meta's managed OVRPlugin wrapper declares `GetHandState` from OVRP 1.44 with 24 bone quaternions, five pinch strengths and five finger-confidence values; `GetSkeleton2` is exposed from OVRP 1.55 and marshals a fixed internal buffer of 70 `Bone` slots plus 19 `BoneCapsule` slots. These are different structures and different API generations. This is reference-wrapper evidence, not yet proof that every target guest uses the same exact revision. The adapter must still verify the native `Posef`/`Bone` packing against the guest's plugin, generate the hand skeleton topology/bind poses, convert world segment frames into parent-local OVR rotations, and only then replace the fail-closed entry points. The C layer deliberately does not cast or write guessed OVR structs.

Vision's 21 points are not a 24-bone skeleton: the layer synthesizes the extra legacy bones (including forearm stub and metacarpal segments) and records which frames are valid. Its current rotations are world-space frames with +Y along each segment; they are not yet OVR's final local rotations. Controller buttons/sticks and optical hand data remain separate input channels.

## SDL lifecycle note

The host uses SDL3's standard iOS main entry point and `SDL_SetiOSAnimationCallback`, returning control to the UIKit run loop between frames. Normal rendering does not draw Vision joints over the game view; diagnostics should be opt-in or limited to loading screens. The alternative `SDL_MAIN_USE_CALLBACKS` mode is avoided because an open SDL issue reports a black-screen failure on physical iOS devices outside the debugger.

## Verification status

No Xcode build, host `make hand_tracking`/`make check`, or physical-device test has been run yet. The regression test is wired into `make check`, but must be executed on a supported macOS build host. The SDL3 xcframework bootstrap and simulator build script are committed, but the source still needs compile verification.

