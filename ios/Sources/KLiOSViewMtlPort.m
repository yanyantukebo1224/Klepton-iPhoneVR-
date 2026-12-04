// Reuse the existing Metal eye compositor on iOS when the iOS runtime is enabled.
// The file is intentionally compiled out in the simulator-only frontend target;
// it must be built against an iOS SDK and linked with the matching Klepton runtime.
#ifndef KL_ENABLE_RUNTIME
#define KL_ENABLE_RUNTIME 0
#endif
#if KL_ENABLE_RUNTIME
#include "../../runtime/gfx/kl_view_mtl.m"
#endif
