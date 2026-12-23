#pragma once

#include <stdint.h>

#define AC_AUDIO_SHM_NAME L"Global\\AllConnectAudioBoostMem"
#define AC_AUDIO_SHM_MAGIC 0x41434150u /* 'ACAP' */
#define AC_AUDIO_SHM_VERSION 2u

#pragma pack(push, 8)
struct AllConnectAudioBoostShm {
    volatile uint32_t magic;
    volatile uint32_t version;
    volatile uint32_t seq;              /* incremented on every control update */
    volatile uint32_t enabled;          /* 0 = bypass, 1 = active */
    volatile uint32_t boost_percent;    /* 100..400 */
    volatile uint32_t ai_clarity;       /* 0 = pure gain+limiter, 1 = full AI Clarity Ultra DSP */
    volatile uint32_t sample_rate;      /* last active sample rate reported by APO */
    volatile uint32_t channels;         /* last active channel count reported by APO */
    volatile uint64_t processed_frames; /* incremented on every APOProcess call */
    volatile uint32_t active_instances; /* live locked APO instances inside audiodg.exe */
    volatile uint32_t reserved;
};
#pragma pack(pop)
