# iOS port status

This branch is a first implementation pass, not a claim that the complete runtime has already built or launched a game on iOS.

| Area | Implemented in this branch | Still required |
|---|---|---|
| SDL3 host | Standard iOS SDL entry point, SDL iOS animation callback, fullscreen monoscopic renderer | Xcode build and physical-device lifecycle/render validation |
| ARKit head tracking | ARSession world tracking and pose publication | iOS SDK compile and physical-device coordinate validation |
| Hand/finger recognition | Vision 21-landmark recognition, 15 Hz inference cap, no stale-frame queue, palm-scale depth estimate, optical palm orientation | Better calibration and temporal smoothing; guest-facing OVRPlugin hand skeleton ABI |
| Joy-Con/controller | GameController discovery, left/right routing, buttons, triggers, sticks, optional GCMotion | Physical Joy-Con pairing test and mapping calibration |
| No-IMU fallback | Optical wrist position/palm orientation when visible; controller buttons/sticks remain separate | Validate with physical controllers lacking motion sensors |
| Simulator | Synthetic hands, touch-driven hand movement, Q/W/A/S controller button injection | UI automation and recorded-input tests |
| Viewer | One-eye SDL diagnostic scene with hand landmark overlay | Guest 3D scene and eye-texture integration; SBS is out of scope for this stage |
| C runtime boot | Optional bridge to `kl_app_configure`, `kl_app_boot`, `kl_app_guest_start` | Build and link an iOS `RUNTIME_SHIP` framework + ANGLE |
 
## Hand tracking caveat

The existing `runtime/xr/kl_ovrp.c` explicitly refuses `ovrp_GetSkeleton2`, `ovrp_GetHandState`, and related hand-skeleton calls because the exact guest ABI/layout is not known. The iOS frontend can recognize and retain Vision's finger joints, but a game will not receive a true OVRPlugin 64-bone hand skeleton until that ABI is recovered and implemented. Optical wrist pose and controller button streams remain independent.

## SDL lifecycle note

The host uses SDL's standard iOS main entry point and `SDL_SetiOSAnimationCallback`, returning control to the UIKit run loop between frames. The alternative `SDL_MAIN_USE_CALLBACKS` mode is avoided because an open SDL issue reports a black-screen failure on physical iOS devices outside the debugger.

## Verification status

No Xcode build or physical-device test has been run yet. The SDL3 xcframework bootstrap and simulator build script are committed, but the source still needs compile verification.

