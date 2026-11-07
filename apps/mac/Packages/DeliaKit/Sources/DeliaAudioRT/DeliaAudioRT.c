#include "DeliaAudioRTLayout.h"
#include <string.h>
#include <mach/mach_time.h>
DeliaRTFlags *DeliaRTRingFlags(DeliaRTRing *r) { return &r->flags; }
uint32_t DeliaRTTakeFlags(DeliaRTFlags *f) { return atomic_exchange_explicit(&f->bits, 0, memory_order_acq_rel); }
void DeliaRTEnable(DeliaRTRing *r, bool enabled) { atomic_store_explicit(&r->enabled, enabled, memory_order_release); }
// spec: recording R13 R17. Every path below is plain C with fixed owned storage.
OSStatus DeliaAudioRTIOProc(AudioObjectID device, const AudioTimeStamp *now,
    const AudioBufferList *input, const AudioTimeStamp *time,
    AudioBufferList *output, const AudioTimeStamp *outputTime, void *context) {
    DeliaRTRing *r = context;
    if (!r || !atomic_load_explicit(&r->enabled, memory_order_acquire)) return noErr;
    uint64_t continuous = mach_continuous_time(), host = mach_absolute_time();
    unsigned long long h = atomic_load_explicit(&r->head, memory_order_relaxed);
    if (h - atomic_load_explicit(&r->tail, memory_order_acquire) >= r->slots) {
        atomic_fetch_or_explicit(&r->flags.bits, 1, memory_order_relaxed); return noErr;
    }
    if (!input || !time || input->mNumberBuffers != r->totalBuffers) {
        atomic_fetch_or_explicit(&r->flags.bits, 2, memory_order_relaxed); return noErr;
    }
    uint32_t bytes = input->mBuffers[r->indices[0]].mDataByteSize;
    if (!bytes || bytes % r->bytesPerFrame) {
        atomic_fetch_or_explicit(&r->flags.bits, 2, memory_order_relaxed); return noErr;
    }
    if (bytes / r->bytesPerFrame > r->frames) {
        atomic_fetch_or_explicit(&r->flags.bits, 1, memory_order_relaxed); return noErr;
    }
    for (uint32_t b = 0; b < r->buffers; ++b) {
        const AudioBuffer *in = &input->mBuffers[r->indices[b]];
        if (!in->mData || in->mNumberChannels != r->channels[b] || in->mDataByteSize != bytes) {
            atomic_fetch_or_explicit(&r->flags.bits, 2, memory_order_relaxed); return noErr;
        }
    }
    size_t slot = h % r->slots;
    for (uint32_t b = 0; b < r->buffers; ++b)
        memcpy(r->data + (slot * r->buffers + b) * r->stride, input->mBuffers[r->indices[b]].mData, bytes);
    r->stamps[slot] = (DeliaRTStamp){time->mHostTime, host, continuous, bytes / r->bytesPerFrame,
        r->formatNumber, (time->mFlags & kAudioTimeStampHostTimeValid) != 0};
    atomic_store_explicit(&r->head, h + 1, memory_order_release);
    return noErr;
}
bool DeliaRTPeek(DeliaRTRing *r, DeliaRTStamp *stamp, const void **data, size_t *stride) {
    unsigned long long t = atomic_load_explicit(&r->tail, memory_order_relaxed);
    if (t == atomic_load_explicit(&r->head, memory_order_acquire)) return false;
    size_t slot = t % r->slots;
    *stamp = r->stamps[slot]; *data = r->data + slot * r->buffers * r->stride; *stride = r->stride;
    return true;
}
void DeliaRTConsume(DeliaRTRing *r) {
    unsigned long long t = atomic_load_explicit(&r->tail, memory_order_relaxed);
    atomic_store_explicit(&r->tail, t + 1, memory_order_release);
}
OSStatus DeliaAudioRTChanged(AudioObjectID object, UInt32 count, const AudioObjectPropertyAddress *addresses, void *context) {
    atomic_fetch_or_explicit(&((DeliaRTFlags *)context)->bits, 4, memory_order_relaxed); return noErr;
}
OSStatus DeliaAudioRTOverload(AudioObjectID object, UInt32 count, const AudioObjectPropertyAddress *addresses, void *context) {
    atomic_fetch_or_explicit(&((DeliaRTFlags *)context)->bits, 8, memory_order_relaxed); return noErr;
}
OSStatus DeliaAudioRTAbnormal(AudioObjectID object, UInt32 count, const AudioObjectPropertyAddress *addresses, void *context) {
    atomic_fetch_or_explicit(&((DeliaRTFlags *)context)->bits, 16, memory_order_relaxed); return noErr;
}
