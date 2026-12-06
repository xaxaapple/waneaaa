/* SPDX-License-Identifier: GPL-2.0-or-later */
/* Audio backend placeholder for Linux/Android builds: the guest's HD Audio controller exists and works,
   its samples are discarded. The Android app replaces this with an AAudio backend. */
#include "audio_mac.h"

void hv_audio_attach_hda(HvHda *hda) { (void)hda; }
void hv_audio_attach(HvVirtioSnd *d) { (void)d; }
void hv_audio_shutdown(void) {}
