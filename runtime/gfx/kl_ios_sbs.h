#ifndef KL_IOS_SBS_H
#define KL_IOS_SBS_H

// iPhone stereo compositor: render one independently letterboxed eye into
// each half of a landscape CAMetalLayer drawable.
int kl_ios_sbs_start(void *metal_layer);
int kl_ios_sbs_present(int pixel_width, int pixel_height);
int kl_ios_sbs_has_frame(void);
void kl_ios_sbs_stop(void);

#endif
