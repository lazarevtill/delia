#ifndef DELIA_AUDIO_RT_LAYOUT_H
#define DELIA_AUDIO_RT_LAYOUT_H
#include "DeliaAudioRT.h"
#include <stdatomic.h>
// Shared only by the C real-time and control targets; excluded from the Swift module.
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2 && ATOMIC_INT_LOCK_FREE == 2 && ATOMIC_BOOL_LOCK_FREE == 2,
    "The audio path requires native lock-free atomics");
struct DeliaRTFlags { atomic_uint bits; };
struct DeliaRTRing {
    atomic_ullong head, tail;
    atomic_bool enabled;
    DeliaRTFlags flags;
    uint32_t slots, frames, buffers, bytesPerFrame, totalBuffers, formatNumber;
    size_t stride;
    uint32_t *indices, *channels;
    DeliaRTStamp *stamps;
    unsigned char *data;
};
#endif
