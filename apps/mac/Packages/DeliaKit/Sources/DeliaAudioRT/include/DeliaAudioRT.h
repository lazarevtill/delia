#ifndef DELIA_AUDIO_RT_H
#define DELIA_AUDIO_RT_H
#include <CoreAudio/CoreAudio.h>
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>
#pragma clang assume_nonnull begin
typedef struct DeliaRTRing DeliaRTRing;
typedef struct DeliaRTFlags DeliaRTFlags;
typedef struct {
    uint64_t host, arrivalHost, arrivalContinuous;
    uint32_t frames, formatNumber;
    bool hostValid;
} DeliaRTStamp;
void DeliaRTEnable(DeliaRTRing *ring, bool enabled);
DeliaRTFlags *DeliaRTRingFlags(DeliaRTRing *ring);
uint32_t DeliaRTTakeFlags(DeliaRTFlags *flags);
bool DeliaRTPeek(DeliaRTRing *ring, DeliaRTStamp *stamp, const void * _Nullable * _Nonnull data, size_t *stride);
void DeliaRTConsume(DeliaRTRing *ring);
OSStatus DeliaAudioRTIOProc(AudioObjectID device, const AudioTimeStamp * _Nonnull now,
    const AudioBufferList * _Nonnull input, const AudioTimeStamp * _Nonnull inputTime,
    AudioBufferList * _Nonnull output, const AudioTimeStamp * _Nonnull outputTime, void * _Nullable context);
OSStatus DeliaAudioRTChanged(AudioObjectID object, UInt32 count,
    const AudioObjectPropertyAddress * _Nonnull addresses, void * _Nullable context);
OSStatus DeliaAudioRTOverload(AudioObjectID object, UInt32 count,
    const AudioObjectPropertyAddress * _Nonnull addresses, void * _Nullable context);
OSStatus DeliaAudioRTAbnormal(AudioObjectID object, UInt32 count,
    const AudioObjectPropertyAddress * _Nonnull addresses, void * _Nullable context);
#pragma clang assume_nonnull end
#endif
