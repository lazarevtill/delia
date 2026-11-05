#include "DeliaAudioControl.h"
#include <DeliaAudioRTLayout.h>
#include <stdlib.h>
#include <string.h>
DeliaRTFlags *DeliaRTCreateFlags(void) {
    DeliaRTFlags *f = calloc(1, sizeof(*f));
    if (f) atomic_init(&f->bits, 0);
    return f;
}
void DeliaRTDestroyFlags(DeliaRTFlags *f) { free(f); }
DeliaRTRing *DeliaRTCreate(uint32_t slots, uint32_t frames, uint32_t buffers,
    uint32_t bytesPerFrame, uint32_t totalBuffers, const uint32_t *indices,
    const uint32_t *channels, uint32_t formatNumber) {
    if (slots < 2 || !frames || !buffers || !bytesPerFrame || !indices || !channels ||
        (uint64_t)frames * bytesPerFrame > SIZE_MAX / buffers / slots) return NULL;
    for (uint32_t b = 0; b < buffers; ++b) if (indices[b] >= totalBuffers || !channels[b]) return NULL;
    DeliaRTRing *r = calloc(1, sizeof(*r));
    if (!r) return NULL;
    r->slots = slots; r->frames = frames; r->buffers = buffers; r->bytesPerFrame = bytesPerFrame;
    r->totalBuffers = totalBuffers; r->formatNumber = formatNumber; r->stride = (size_t)frames * bytesPerFrame;
    atomic_init(&r->head, 0); atomic_init(&r->tail, 0); atomic_init(&r->enabled, false); atomic_init(&r->flags.bits, 0);
    r->indices = calloc(buffers, sizeof(uint32_t)); r->channels = calloc(buffers, sizeof(uint32_t));
    r->stamps = calloc(slots, sizeof(DeliaRTStamp)); r->data = calloc(slots, buffers * r->stride);
    if (!r->indices || !r->channels || !r->stamps || !r->data) { DeliaRTDestroy(r); return NULL; }
    memcpy(r->indices, indices, buffers * sizeof(uint32_t)); memcpy(r->channels, channels, buffers * sizeof(uint32_t));
    return r;
}
void DeliaRTDestroy(DeliaRTRing *r) {
    if (!r) return;
    free(r->indices); free(r->channels); free(r->stamps); free(r->data); free(r);
}
