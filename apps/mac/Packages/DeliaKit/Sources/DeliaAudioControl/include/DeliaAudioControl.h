#ifndef DELIA_AUDIO_CONTROL_H
#define DELIA_AUDIO_CONTROL_H
#include <DeliaAudioRT.h>
#pragma clang assume_nonnull begin
// Control/writer only. No allocation API below is called by an IOProc or listener.
DeliaRTRing * _Nullable DeliaRTCreate(uint32_t slots, uint32_t frames, uint32_t buffers,
    uint32_t bytesPerFrame, uint32_t totalBuffers, const uint32_t *indices,
    const uint32_t *channels, uint32_t formatNumber);
void DeliaRTDestroy(DeliaRTRing * _Nullable ring);
DeliaRTFlags * _Nullable DeliaRTCreateFlags(void);
void DeliaRTDestroyFlags(DeliaRTFlags *flags);
#pragma clang assume_nonnull end
#endif
