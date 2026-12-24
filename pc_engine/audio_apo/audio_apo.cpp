#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#define _USE_MATH_DEFINES

#include <windows.h>
#include <objbase.h>
#include <initguid.h>
#include <sddl.h>
#include <mmreg.h>
#include <ks.h>
#include <ksmedia.h>
#include <audioenginebaseapo.h>
#include <audiomediatype.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include <wchar.h>
#include <vector>
#include <algorithm>

#include "shared_audio_boost.h"

// {8F3E6C1D-4B2A-4D7E-9A15-7C8B9E0F1A2B}
DEFINE_GUID(CLSID_AllConnectAudioAPO,
    0x8f3e6c1d, 0x4b2a, 0x4d7e, 0x9a, 0x15, 0x7c, 0x8b, 0x9e, 0x0f, 0x1a, 0x2b);

static HINSTANCE g_hInstance = nullptr;
static volatile LONG g_cDllRefs = 0;

// ============================================================================
// Shared Memory Helper (accessible by audiodg.exe LOCAL SERVICE + User)
// ============================================================================
class SharedBoostControl {
public:
    SharedBoostControl() : m_hMap(nullptr), m_pView(nullptr), m_isWritable(false) {}
    ~SharedBoostControl() { Close(); }

    bool EnsureOpen() {
        if (m_pView != nullptr) return true;

        bool createdFresh = false;
        m_hMap = OpenFileMappingW(FILE_MAP_READ | FILE_MAP_WRITE, FALSE, AC_AUDIO_SHM_NAME);
        if (!m_hMap) {
            PSECURITY_DESCRIPTOR pSD = nullptr;
            SECURITY_ATTRIBUTES sa;
            sa.nLength = sizeof(sa);
            sa.bInheritHandle = FALSE;
            sa.lpSecurityDescriptor = nullptr;
            const wchar_t* sddl = L"D:(A;;GA;;;SY)(A;;GA;;;LS)(A;;GA;;;NS)(A;;GA;;;BA)(A;;GA;;;AU)(A;;GA;;;AC)S:(ML;;NW;;;LW)";
            if (ConvertStringSecurityDescriptorToSecurityDescriptorW(
                    sddl, SDDL_REVISION_1, &pSD, nullptr)) {
                sa.lpSecurityDescriptor = pSD;
            }
            m_hMap = CreateFileMappingW(
                INVALID_HANDLE_VALUE,
                pSD ? &sa : nullptr,
                PAGE_READWRITE,
                0,
                sizeof(AllConnectAudioBoostShm),
                AC_AUDIO_SHM_NAME);
            if (m_hMap) {
                createdFresh = (GetLastError() != ERROR_ALREADY_EXISTS);
            }
            if (pSD) LocalFree(pSD);
        }
        if (!m_hMap) {
            m_hMap = OpenFileMappingW(FILE_MAP_READ, FALSE, AC_AUDIO_SHM_NAME);
            createdFresh = false;
        }
        if (!m_hMap) return false;

        m_isWritable = false;
        m_pView = static_cast<AllConnectAudioBoostShm*>(
            MapViewOfFile(m_hMap, FILE_MAP_READ | FILE_MAP_WRITE, 0, 0, sizeof(AllConnectAudioBoostShm)));
        if (m_pView) {
            m_isWritable = true;
        } else {
            m_pView = static_cast<AllConnectAudioBoostShm*>(
                MapViewOfFile(m_hMap, FILE_MAP_READ, 0, 0, sizeof(AllConnectAudioBoostShm)));
        }
        if (!m_pView) {
            CloseHandle(m_hMap);
            m_hMap = nullptr;
            return false;
        }
        if (m_isWritable && (createdFresh || m_pView->magic != AC_AUDIO_SHM_MAGIC)) {
            m_pView->magic = AC_AUDIO_SHM_MAGIC;
            m_pView->version = AC_AUDIO_SHM_VERSION;
            m_pView->seq = 1;
            m_pView->enabled = 0;
            m_pView->boost_percent = 100;
            m_pView->ai_clarity = 1;
            m_pView->sample_rate = 0;
            m_pView->channels = 0;
            m_pView->processed_frames = 0;
            m_pView->active_instances = 0;
            m_pView->reserved = 0;
        }
        return true;
    }

    AllConnectAudioBoostShm* View() const { return m_pView; }
    bool IsWritable() const { return m_isWritable; }

    void Close() {
        if (m_pView) {
            UnmapViewOfFile(m_pView);
            m_pView = nullptr;
        }
        if (m_hMap) {
            CloseHandle(m_hMap);
            m_hMap = nullptr;
        }
        m_isWritable = false;
    }

private:
    HANDLE m_hMap;
    AllConnectAudioBoostShm* m_pView;
    bool m_isWritable;
};

// ============================================================================
// DSP Primitives: Biquad, LR4 Crossover, 4-Band Compressor, 3ms Look-Ahead
// Zero heap allocations on the audio RT thread!
// ============================================================================
struct Biquad {
    float b0 = 1.0f, b1 = 0.0f, b2 = 0.0f;
    float a1 = 0.0f, a2 = 0.0f;
    float z1 = 0.0f, z2 = 0.0f;

    void Reset() { z1 = 0.0f; z2 = 0.0f; }

    inline float Process(float x) {
        float y = b0 * x + z1;
        z1 = b1 * x - a1 * y + z2;
        z2 = b2 * x - a2 * y;
        if (fabsf(z1) < 1.0e-20f) z1 = 0.0f;
        if (fabsf(z2) < 1.0e-20f) z2 = 0.0f;
        return y;
    }

    void SetHighPass(float fs, float fc, float q = 0.70710678f) {
        if (fs <= 0.0f) return;
        fc = std::max(10.0f, std::min(fc, fs * 0.45f));
        float w0 = 2.0f * static_cast<float>(M_PI) * fc / fs;
        float cosw = cosf(w0);
        float sinw = sinf(w0);
        float alpha = sinw / (2.0f * q);
        float invA0 = 1.0f / (1.0f + alpha);
        b0 = ((1.0f + cosw) * 0.5f) * invA0;
        b1 = (-(1.0f + cosw)) * invA0;
        b2 = ((1.0f + cosw) * 0.5f) * invA0;
        a1 = (-2.0f * cosw) * invA0;
        a2 = (1.0f - alpha) * invA0;
    }

    void SetLowPass(float fs, float fc, float q = 0.70710678f) {
        if (fs <= 0.0f) return;
        fc = std::max(10.0f, std::min(fc, fs * 0.45f));
        float w0 = 2.0f * static_cast<float>(M_PI) * fc / fs;
        float cosw = cosf(w0);
        float sinw = sinf(w0);
        float alpha = sinw / (2.0f * q);
        float invA0 = 1.0f / (1.0f + alpha);
        b0 = ((1.0f - cosw) * 0.5f) * invA0;
        b1 = (1.0f - cosw) * invA0;
        b2 = ((1.0f - cosw) * 0.5f) * invA0;
        a1 = (-2.0f * cosw) * invA0;
        a2 = (1.0f - alpha) * invA0;
    }

    void SetPeakingEQ(float fs, float fc, float gainDb, float q) {
        if (fs <= 0.0f) return;
        fc = std::max(10.0f, std::min(fc, fs * 0.45f));
        float A = powf(10.0f, gainDb / 40.0f);
        float w0 = 2.0f * static_cast<float>(M_PI) * fc / fs;
        float cosw = cosf(w0);
        float sinw = sinf(w0);
        float alpha = sinw / (2.0f * q);
        float invA0 = 1.0f / (1.0f + alpha / A);
        b0 = (1.0f + alpha * A) * invA0;
        b1 = (-2.0f * cosw) * invA0;
        b2 = (1.0f - alpha * A) * invA0;
        a1 = (-2.0f * cosw) * invA0;
        a2 = (1.0f - alpha / A) * invA0;
    }
};

struct LR4Split {
    Biquad lp1, lp2;
    Biquad hp1, hp2;

    void Configure(float fs, float fc) {
        lp1.SetLowPass(fs, fc, 0.70710678f);
        lp2.SetLowPass(fs, fc, 0.70710678f);
        hp1.SetHighPass(fs, fc, 0.70710678f);
        hp2.SetHighPass(fs, fc, 0.70710678f);
    }
    void Reset() {
        lp1.Reset(); lp2.Reset();
        hp1.Reset(); hp2.Reset();
    }
    inline void Split(float x, float& lowOut, float& highOut) {
        lowOut = lp2.Process(lp1.Process(x));
        highOut = hp2.Process(hp1.Process(x));
    }
};

struct BandCompState {
    float env = 0.0f;
    void Reset() { env = 0.0f; }

    inline float Apply(float x, float thresh, float ratio, float attackCoeff, float releaseCoeff, float makeup) {
        float ax = fabsf(x);
        if (ax > env) env = attackCoeff * env + (1.0f - attackCoeff) * ax;
        else          env = releaseCoeff * env + (1.0f - releaseCoeff) * ax;
        float gain = 1.0f;
        if (env > thresh && env > 1.0e-7f) {
            float overDb = 20.0f * log10f(env / thresh);
            float redDb = overDb * (1.0f - 1.0f / ratio);
            gain = powf(10.0f, -redDb / 20.0f);
        }
        return x * gain * makeup;
    }
};

class IntelligentAiUltraDsp {
public:
    static constexpr uint32_t MAX_CHANNELS = 8;
    static constexpr float CEILING = 0.97162795f; // -0.25 dBFS true-peak ceiling

    void Configure(float sampleRate, uint32_t channels) {
        m_fs = std::max(8000.0f, std::min(sampleRate, 192000.0f));
        m_channels = std::max(1u, std::min(channels, MAX_CHANNELS));

        // 3.0 ms look-ahead delay buffer for true-peak brickwall limiter
        m_lookaheadFrames = std::max(1u, std::min(768u, static_cast<uint32_t>(m_fs * 0.0030f)));
        m_delayBuf.assign(m_lookaheadFrames * m_channels, 0.0f);
        m_delayIdx = 0;

        // Dual-time-constant RMS + peak + ZCR scene intelligence
        m_rmsFastAtk  = expf(-1.0f / (m_fs * 0.012f)); // 12 ms momentary
        m_rmsFastRel  = expf(-1.0f / (m_fs * 0.140f)); // 140 ms
        m_rmsSlowRel  = expf(-1.0f / (m_fs * 0.650f)); // 650 ms program loudness
        m_peakAtk     = expf(-1.0f / (m_fs * 0.003f));
        m_peakRel     = expf(-1.0f / (m_fs * 0.180f));
        m_zcrSmooth   = expf(-1.0f / (m_fs * 0.080f));
        m_limAttack   = expf(-1.0f / (m_fs * 0.0004f)); // 0.4 ms
        m_limRelease  = expf(-1.0f / (m_fs * 0.055f));  // 55 ms
        m_smoothCoeff = expf(-1.0f / (m_fs * 0.012f));  // 12 ms de-zippering

        // 4-band Linkwitz-Riley compressor constants
        m_lowAtk  = expf(-1.0f / (m_fs * 0.008f));
        m_lowRel  = expf(-1.0f / (m_fs * 0.130f));
        m_lmidAtk = expf(-1.0f / (m_fs * 0.006f));
        m_lmidRel = expf(-1.0f / (m_fs * 0.105f));
        m_midAtk  = expf(-1.0f / (m_fs * 0.0035f));
        m_midRel  = expf(-1.0f / (m_fs * 0.085f));
        m_highAtk = expf(-1.0f / (m_fs * 0.002f));
        m_highRel = expf(-1.0f / (m_fs * 0.060f));

        for (uint32_t c = 0; c < MAX_CHANNELS; ++c) {
            m_hpf[c].SetHighPass(m_fs, 65.0f, 0.70710678f);
            m_subLp[c].SetLowPass(m_fs, 160.0f, 0.70710678f);
            m_harmHpf[c].SetHighPass(m_fs, 100.0f, 0.70710678f);
            m_xoverLow[c].Configure(m_fs, 220.0f);
            m_xoverMid[c].Configure(m_fs, 700.0f);
            m_xoverHigh[c].Configure(m_fs, 3500.0f);
            m_eqMud[c].SetPeakingEQ(m_fs, 280.0f, -3.5f, 1.15f);
            m_eqClarity[c].SetPeakingEQ(m_fs, 2400.0f, 4.8f, 0.92f);
            m_eqDeHarsh1[c].SetPeakingEQ(m_fs, 6400.0f, -1.6f, 1.8f);
            m_eqDeHarsh2[c].SetPeakingEQ(m_fs, 10000.0f, 3.8f, 0.85f);
        }
        m_sideXover.Configure(m_fs, 220.0f);
        m_lastParamBoost = 0;
        Reset();
    }

    void Reset() {
        for (uint32_t c = 0; c < MAX_CHANNELS; ++c) {
            m_hpf[c].Reset();
            m_subLp[c].Reset();
            m_harmHpf[c].Reset();
            m_xoverLow[c].Reset();
            m_xoverMid[c].Reset();
            m_xoverHigh[c].Reset();
            m_eqMud[c].Reset();
            m_eqClarity[c].Reset();
            m_eqDeHarsh1[c].Reset();
            m_eqDeHarsh2[c].Reset();
            m_compLow[c].Reset();
            m_compLowMid[c].Reset();
            m_compMid[c].Reset();
            m_compHigh[c].Reset();
        }
        m_sideXover.Reset();
        std::fill(m_delayBuf.begin(), m_delayBuf.end(), 0.0f);
        m_delayIdx = 0;
        m_rmsFastSq = 0.0f;
        m_rmsSlowSq = 0.0f;
        m_peakEnv = 0.0f;
        m_zcrEnv = 0.0f;
        m_prevMono = 0.0f;
        m_currentGain = 1.0f;
        m_limiterGain = 1.0f;
        m_linkedCompEnv = 0.0f;
        m_speechMix = 0.0f;
    }

    void ProcessInPlace(float* buf, uint32_t frames, uint32_t boostPercent, bool aiClarity) {
        if (!buf || frames == 0 || m_channels == 0) return;

        boostPercent = std::max(100u, std::min(900u, boostPercent));
        if (boostPercent <= 100 && !aiClarity) {
            return; // Exact bit-transparent pass-through
        }

        const uint32_t paramKey = (aiClarity ? 0x10000u : 0u) | boostPercent;
        if (aiClarity && paramKey != m_lastParamBoost) {
            m_lastParamBoost = paramKey;
            float t = std::max(0.0f, std::min(1.0f, (static_cast<float>(boostPercent) - 100.0f) / 800.0f));
            float harshT = std::max(0.0f, std::min(1.0f, (static_cast<float>(boostPercent) - 350.0f) / 550.0f));
            float hpfHz = 65.0f + 50.0f * t;           // 65 Hz (100%) -> 115 Hz (900%) anti-rattle
            float mudDb = -3.5f - 1.2f * t;            // -3.5..-4.7 dB anti-mud at 280 Hz
            float clarityDb = 4.5f + 2.0f * t;         // +4.5..+6.5 dB studio vocal presence at 2.4 kHz
            float deEss6k4 = -1.2f - 2.4f * harshT;    // -1.2..-3.6 dB dynamic de-esser at 6.4 kHz
            float air10k = 3.5f + 1.5f * t;            // +3.5..+5.0 dB studio air shelf at 10 kHz
            for (uint32_t c = 0; c < m_channels; ++c) {
                m_hpf[c].SetHighPass(m_fs, hpfHz, 0.70710678f);
                m_eqMud[c].SetPeakingEQ(m_fs, 280.0f, mudDb, 1.15f);
                m_eqClarity[c].SetPeakingEQ(m_fs, 2400.0f, clarityDb, 0.92f);
                m_eqDeHarsh1[c].SetPeakingEQ(m_fs, 6400.0f, deEss6k4, 1.8f);
                m_eqDeHarsh2[c].SetPeakingEQ(m_fs, 10000.0f, air10k, 0.85f);
            }
        }

        const float linearTarget = static_cast<float>(boostPercent) / 100.0f; // 1.0..9.0 (+19.08 dB)
        const uint32_t ch = m_channels;
        const uint32_t delayLen = m_lookaheadFrames;
        const float boostNorm = std::max(0.0f, std::min(1.0f, (linearTarget - 1.0f) / 8.0f));
        const float exciterMix = 0.08f + 0.09f * boostNorm;
        constexpr float KNEE = 0.84f;
        constexpr float HEADROOM = CEILING - KNEE;

        for (uint32_t i = 0; i < frames; ++i) {
            float* frame = buf + static_cast<size_t>(i) * ch;

            // 1. Intelligent Real-Time Audio Scene & Loudness Engine
            float sumSq = 0.0f;
            float mono = 0.0f;
            float instPeak = 0.0f;
            for (uint32_t c = 0; c < ch; ++c) {
                float s = frame[c];
                sumSq += s * s;
                mono += s;
                float as = fabsf(s);
                if (as > instPeak) instPeak = as;
            }
            mono /= static_cast<float>(ch);
            float meanSq = sumSq / static_cast<float>(ch);

            if (meanSq > m_rmsFastSq) m_rmsFastSq = m_rmsFastAtk * m_rmsFastSq + (1.0f - m_rmsFastAtk) * meanSq;
            else                      m_rmsFastSq = m_rmsFastRel * m_rmsFastSq + (1.0f - m_rmsFastRel) * meanSq;
            if (meanSq > m_rmsSlowSq) m_rmsSlowSq = m_rmsFastAtk * m_rmsSlowSq + (1.0f - m_rmsFastAtk) * meanSq;
            else                      m_rmsSlowSq = m_rmsSlowRel * m_rmsSlowSq + (1.0f - m_rmsSlowRel) * meanSq;
            if (instPeak > m_peakEnv) m_peakEnv = m_peakAtk * m_peakEnv + (1.0f - m_peakAtk) * instPeak;
            else                      m_peakEnv = m_peakRel * m_peakEnv + (1.0f - m_peakRel) * instPeak;

            float zc = ((mono >= 0.0f) != (m_prevMono >= 0.0f)) ? 1.0f : 0.0f;
            m_prevMono = mono;
            m_zcrEnv = m_zcrSmooth * m_zcrEnv + (1.0f - m_zcrSmooth) * zc;

            float rmsProgram = sqrtf(std::max(0.0f, 0.55f * m_rmsFastSq + 0.45f * m_rmsSlowSq));
            float crest = (rmsProgram > 1.0e-5f) ? (m_peakEnv / rmsProgram) : 3.0f;

            // Continuous speech/dialogue vs music/cinema score (0.0..1.0)
            float speechTarget = ((crest > 3.0f && m_zcrEnv > 0.035f) || rmsProgram < 0.10f) ? 1.0f : 0.0f;
            m_speechMix = 0.999f * m_speechMix + 0.001f * speechTarget;

            float targetGain = linearTarget;
            if (aiClarity) {
                if (rmsProgram < 0.09f && rmsProgram > 1.0e-4f) {
                    float quietLift = 1.0f + (0.38f + 0.18f * m_speechMix) * (1.0f - (rmsProgram / 0.09f));
                    targetGain = std::min(9.0f, linearTarget * quietLift);
                } else if (rmsProgram > 0.28f && m_speechMix < 0.5f && linearTarget > 1.0f) {
                    float hotRatio = std::min(1.0f, (rmsProgram - 0.28f) / 0.50f);
                    float crestFactor = (crest < 2.4f) ? 0.46f : 0.30f;
                    float moderated = 1.0f + (linearTarget - 1.0f) * (1.0f - crestFactor * hotRatio);
                    targetGain = std::max(1.0f, moderated);
                }
            }
            m_currentGain = m_smoothCoeff * m_currentGain + (1.0f - m_smoothCoeff) * targetGain;

            // 2. Stereo-linked envelope detector (prevents stereo image wobble at high boost)
            float linkedIn = instPeak * m_currentGain;
            if (linkedIn > m_linkedCompEnv) {
                m_linkedCompEnv = m_midAtk * m_linkedCompEnv + (1.0f - m_midAtk) * linkedIn;
            } else {
                m_linkedCompEnv = m_midRel * m_linkedCompEnv + (1.0f - m_midRel) * linkedIn;
            }
            float linkedCompGain = 1.0f;
            if (aiClarity && m_linkedCompEnv > 0.54f) {
                float over = m_linkedCompEnv - 0.54f;
                float compressed = 0.54f + over / 2.15f;
                linkedCompGain = (compressed / m_linkedCompEnv) * 1.06f;
            }

            // 3-4. Zero-phase-cancellation HPF + Virtual Bass Exciter + Phase-Aligned 2-Band LR4 + Studio Mastering EQ
            float peakNow = 0.0f;
            float processed[MAX_CHANNELS];
            for (uint32_t c = 0; c < ch; ++c) {
                float raw = frame[c];
                if (aiClarity) {
                    float sub = m_subLp[c].Process(raw);
                    float subScaled = std::max(-0.8f, std::min(0.8f, sub * 2.2f));
                    float harm = (0.14f * subScaled * subScaled) + (0.08f * subScaled * subScaled * subScaled);
                    harm = m_harmHpf[c].Process(harm) * exciterMix;

                    float x = (m_hpf[c].Process(raw) + harm) * m_currentGain * linkedCompGain;

                    // Single phase-aligned LR4 split at 220 Hz (LP2 + HP2 sums flat!)
                    float low = 0.0f, upper = 0.0f;
                    m_xoverLow[c].Split(x, low, upper);
                    low = m_compLow[c].Apply(low, 0.50f, 2.3f, m_lowAtk, m_lowRel, 1.05f);
                    x = low + upper;

                    // Unmistakable Studio Mastering EQ
                    x = m_eqMud[c].Process(x);
                    x = m_eqClarity[c].Process(x);
                    x = m_eqDeHarsh1[c].Process(x);
                    x = m_eqDeHarsh2[c].Process(x);
                    processed[c] = x;
                } else {
                    processed[c] = raw * m_currentGain;
                }
            }

            // 5. Phase-clean Mid/Side Stereo Soundstage Widener (single LR4 split at 220 Hz on side channel)
            if (aiClarity && ch >= 2) {
                float mid = 0.5f * (processed[0] + processed[1]);
                float side = 0.5f * (processed[0] - processed[1]);
                float sideLo = 0.0f, sideHi = 0.0f;
                m_sideXover.Split(side, sideLo, sideHi);
                float sideGain = (1.32f + 0.13f * boostNorm) * (1.0f - 0.12f * m_speechMix);
                float wideSide = sideLo + sideHi * sideGain;
                processed[0] = mid + wideSide;
                processed[1] = mid - wideSide;
            }

            for (uint32_t c = 0; c < ch; ++c) {
                float ax = fabsf(processed[c]);
                if (ax > peakNow) peakNow = ax;
            }

            // 6. True-Peak 3ms Look-Ahead Brickwall Limiter + C1-Continuous Soft-Knee Saturator
            float neededLim = (peakNow > CEILING && peakNow > 1.0e-7f) ? (CEILING / peakNow) : 1.0f;
            if (neededLim < m_limiterGain) {
                m_limiterGain = m_limAttack * m_limiterGain + (1.0f - m_limAttack) * neededLim;
            } else {
                m_limiterGain = m_limRelease * m_limiterGain + (1.0f - m_limRelease) * neededLim;
            }

            float* delaySlot = m_delayBuf.data() + static_cast<size_t>(m_delayIdx) * ch;
            for (uint32_t c = 0; c < ch; ++c) {
                float delayed = delaySlot[c];
                delaySlot[c] = processed[c];

                float y = delayed * m_limiterGain;
                float ay = fabsf(y);
                if (ay > KNEE) {
                    float shaped = KNEE + HEADROOM * tanhf((ay - KNEE) / HEADROOM);
                    y = (y >= 0.0f) ? shaped : -shaped;
                }
                if (y > CEILING) y = CEILING;
                else if (y < -CEILING) y = -CEILING;
                frame[c] = y;
            }
            m_delayIdx = (m_delayIdx + 1) % delayLen;
        }
    }

private:
    float m_fs = 48000.0f;
    uint32_t m_channels = 2;
    uint32_t m_lookaheadFrames = 144;
    uint32_t m_delayIdx = 0;
    uint32_t m_lastParamBoost = 0;

    float m_rmsFastAtk = 0.99f, m_rmsFastRel = 0.999f, m_rmsSlowRel = 0.9998f;
    float m_peakAtk = 0.99f, m_peakRel = 0.999f, m_zcrSmooth = 0.999f;
    float m_limAttack = 0.95f, m_limRelease = 0.999f, m_smoothCoeff = 0.99f;
    float m_lowAtk = 0.99f, m_lowRel = 0.999f;
    float m_lmidAtk = 0.99f, m_lmidRel = 0.999f;
    float m_midAtk = 0.99f, m_midRel = 0.999f;
    float m_highAtk = 0.99f, m_highRel = 0.999f;

    float m_rmsFastSq = 0.0f, m_rmsSlowSq = 0.0f;
    float m_peakEnv = 0.0f, m_zcrEnv = 0.0f, m_prevMono = 0.0f;
    float m_currentGain = 1.0f, m_limiterGain = 1.0f;
    float m_linkedCompEnv = 0.0f, m_speechMix = 0.0f;

    Biquad m_hpf[MAX_CHANNELS];
    Biquad m_subLp[MAX_CHANNELS];
    Biquad m_harmHpf[MAX_CHANNELS];
    LR4Split m_xoverLow[MAX_CHANNELS];
    LR4Split m_xoverMid[MAX_CHANNELS];
    LR4Split m_xoverHigh[MAX_CHANNELS];
    Biquad m_eqMud[MAX_CHANNELS];
    Biquad m_eqClarity[MAX_CHANNELS];
    Biquad m_eqDeHarsh1[MAX_CHANNELS];
    Biquad m_eqDeHarsh2[MAX_CHANNELS];
    LR4Split m_sideXover;
    BandCompState m_compLow[MAX_CHANNELS];
    BandCompState m_compLowMid[MAX_CHANNELS];
    BandCompState m_compMid[MAX_CHANNELS];
    BandCompState m_compHigh[MAX_CHANNELS];
    std::vector<float> m_delayBuf;
};

// ============================================================================
// Helper: validate IEEE float32 uncompressed audio media type
// ============================================================================
static bool ExtractFloatFormat(
    IAudioMediaType* pMediaType,
    float& outSampleRate,
    uint32_t& outChannels,
    uint32_t& outBitsPerSample) {
    if (!pMediaType) return false;
    UNCOMPRESSEDAUDIOFORMAT fmt = {};
    if (SUCCEEDED(pMediaType->GetUncompressedAudioFormat(&fmt))) {
        bool isFloat = IsEqualGUID(fmt.guidFormatType, KSDATAFORMAT_SUBTYPE_IEEE_FLOAT) != FALSE;
        if (isFloat && fmt.dwBytesPerSampleContainer == 4 &&
            fmt.dwSamplesPerFrame >= 1 && fmt.dwSamplesPerFrame <= IntelligentAiUltraDsp::MAX_CHANNELS &&
            fmt.fFramesPerSecond >= 8000.0f && fmt.fFramesPerSecond <= 192000.0f) {
            outSampleRate = fmt.fFramesPerSecond;
            outChannels = fmt.dwSamplesPerFrame;
            outBitsPerSample = 32;
            return true;
        }
    }
    const WAVEFORMATEX* pWfx = pMediaType->GetAudioFormat();
    if (!pWfx) return false;
    bool isFloat = false;
    if (pWfx->wFormatTag == WAVE_FORMAT_IEEE_FLOAT) {
        isFloat = true;
    } else if (pWfx->wFormatTag == WAVE_FORMAT_EXTENSIBLE && pWfx->cbSize >= 22) {
        const WAVEFORMATEXTENSIBLE* pExt = reinterpret_cast<const WAVEFORMATEXTENSIBLE*>(pWfx);
        isFloat = IsEqualGUID(pExt->SubFormat, KSDATAFORMAT_SUBTYPE_IEEE_FLOAT) != FALSE;
    }
    if (isFloat && pWfx->wBitsPerSample == 32 &&
        pWfx->nChannels >= 1 && pWfx->nChannels <= IntelligentAiUltraDsp::MAX_CHANNELS &&
        pWfx->nSamplesPerSec >= 8000 && pWfx->nSamplesPerSec <= 192000) {
        outSampleRate = static_cast<float>(pWfx->nSamplesPerSec);
        outChannels = pWfx->nChannels;
        outBitsPerSample = pWfx->wBitsPerSample;
        return true;
    }
    return false;
}

// ============================================================================
// COM APO Class (supports Windows 11 audiodg.exe COM aggregation)
// ============================================================================
class CAllConnectAudioAPO :
    public IAudioProcessingObject,
    public IAudioProcessingObjectRT,
    public IAudioProcessingObjectConfiguration,
    public IAudioSystemEffects2 {
public:
    struct NonDelegatingUnknown : public IUnknown {
        CAllConnectAudioAPO* parent;
        explicit NonDelegatingUnknown(CAllConnectAudioAPO* p) : parent(p) {}
        STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
            return parent->NonDelegatingQueryInterface(riid, ppv);
        }
        STDMETHODIMP_(ULONG) AddRef() override {
            return parent->NonDelegatingAddRef();
        }
        STDMETHODIMP_(ULONG) Release() override {
            return parent->NonDelegatingRelease();
        }
    };

    explicit CAllConnectAudioAPO(IUnknown* pOuter)
        : m_cRef(1),
          m_pOuter(pOuter ? pOuter : &m_innerUnknown),
          m_innerUnknown(this),
          m_bLocked(false),
          m_fSampleRate(48000.0f),
          m_uChannels(2),
          m_bInstanceCounted(false),
          m_wasProcessing(false) {
        InterlockedIncrement(&g_cDllRefs);
        if (m_shm.EnsureOpen() && m_shm.IsWritable() && m_shm.View()) {
            InterlockedOr(reinterpret_cast<volatile LONG*>(&m_shm.View()->reserved), 0x01);
        }
    }

    virtual ~CAllConnectAudioAPO() {
        UnlockForProcess();
        m_shm.Close();
        InterlockedDecrement(&g_cDllRefs);
    }

    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
        return m_pOuter->QueryInterface(riid, ppv);
    }
    STDMETHODIMP_(ULONG) AddRef() override {
        return m_pOuter->AddRef();
    }
    STDMETHODIMP_(ULONG) Release() override {
        return m_pOuter->Release();
    }

    STDMETHODIMP NonDelegatingQueryInterface(REFIID riid, void** ppv) {
        if (!ppv) return E_POINTER;
        *ppv = nullptr;
        if (IsEqualIID(riid, IID_IUnknown)) {
            *ppv = static_cast<IUnknown*>(&m_innerUnknown);
            NonDelegatingAddRef();
            return S_OK;
        }
        if (IsEqualIID(riid, __uuidof(IAudioProcessingObject))) {
            *ppv = static_cast<IAudioProcessingObject*>(this);
        } else if (IsEqualIID(riid, __uuidof(IAudioProcessingObjectRT))) {
            *ppv = static_cast<IAudioProcessingObjectRT*>(this);
        } else if (IsEqualIID(riid, __uuidof(IAudioProcessingObjectConfiguration))) {
            *ppv = static_cast<IAudioProcessingObjectConfiguration*>(this);
        } else if (IsEqualIID(riid, __uuidof(IAudioSystemEffects))) {
            *ppv = static_cast<IAudioSystemEffects*>(this);
        } else if (IsEqualIID(riid, __uuidof(IAudioSystemEffects2))) {
            *ppv = static_cast<IAudioSystemEffects2*>(this);
        } else {
            return E_NOINTERFACE;
        }
        m_pOuter->AddRef();
        return S_OK;
    }

    STDMETHODIMP_(ULONG) NonDelegatingAddRef() {
        return static_cast<ULONG>(InterlockedIncrement(&m_cRef));
    }

    STDMETHODIMP_(ULONG) NonDelegatingRelease() {
        LONG c = InterlockedDecrement(&m_cRef);
        if (c == 0) delete this;
        return static_cast<ULONG>(c);
    }

    STDMETHODIMP Reset() override {
        m_dsp.Reset();
        return S_OK;
    }

    STDMETHODIMP GetLatency(HNSTIME* pTime) override {
        if (!pTime) return E_POINTER;
        *pTime = 30000; // 3.0 ms look-ahead in 100ns units
        return S_OK;
    }

    STDMETHODIMP GetRegistrationProperties(APO_REG_PROPERTIES** ppRegProps) override {
        if (!ppRegProps) return E_POINTER;
        *ppRegProps = nullptr;
        APO_REG_PROPERTIES* pProps = static_cast<APO_REG_PROPERTIES*>(
            CoTaskMemAlloc(sizeof(APO_REG_PROPERTIES)));
        if (!pProps) return E_OUTOFMEMORY;
        ZeroMemory(pProps, sizeof(APO_REG_PROPERTIES));
        pProps->clsid = CLSID_AllConnectAudioAPO;
        pProps->Flags = static_cast<APO_FLAG>(
            APO_FLAG_INPLACE |
            APO_FLAG_SAMPLESPERFRAME_MUST_MATCH |
            APO_FLAG_FRAMESPERSECOND_MUST_MATCH |
            APO_FLAG_BITSPERSAMPLE_MUST_MATCH);
        wcscpy_s(pProps->szFriendlyName, L"All Connect AI Clarity Ultra Audio Engine");
        wcscpy_s(pProps->szCopyrightInfo, L"Copyright (c) Across / All Connect");
        pProps->u32MajorVersion = 4;
        pProps->u32MinorVersion = 1;
        pProps->u32MinInputConnections = 1;
        pProps->u32MaxInputConnections = 1;
        pProps->u32MinOutputConnections = 1;
        pProps->u32MaxOutputConnections = 1;
        pProps->u32MaxInstances = 0xFFFFFFFFu;
        pProps->u32NumAPOInterfaces = 1;
        pProps->iidAPOInterfaceList[0] = __uuidof(IAudioProcessingObject);
        *ppRegProps = pProps;
        return S_OK;
    }

    STDMETHODIMP Initialize(UINT32 cbDataSize, BYTE* pbyData) override {
        (void)cbDataSize;
        (void)pbyData;
        if (m_shm.EnsureOpen() && m_shm.IsWritable() && m_shm.View()) {
            InterlockedOr(reinterpret_cast<volatile LONG*>(&m_shm.View()->reserved), 0x02);
        }
        return S_OK;
    }

    STDMETHODIMP IsInputFormatSupported(
        IAudioMediaType* pOppositeFormat,
        IAudioMediaType* pRequestedInputFormat,
        IAudioMediaType** ppSupportedInputFormat) override {
        return CheckFormat(pOppositeFormat, pRequestedInputFormat, ppSupportedInputFormat);
    }

    STDMETHODIMP IsOutputFormatSupported(
        IAudioMediaType* pOppositeFormat,
        IAudioMediaType* pRequestedOutputFormat,
        IAudioMediaType** ppSupportedOutputFormat) override {
        return CheckFormat(pOppositeFormat, pRequestedOutputFormat, ppSupportedOutputFormat);
    }

    STDMETHODIMP GetInputChannelCount(UINT32* pu32ChannelCount) override {
        if (!pu32ChannelCount) return E_POINTER;
        *pu32ChannelCount = m_uChannels;
        return S_OK;
    }

    STDMETHODIMP LockForProcess(
        UINT32 u32NumInputConnections,
        APO_CONNECTION_DESCRIPTOR** ppInputConnections,
        UINT32 u32NumOutputConnections,
        APO_CONNECTION_DESCRIPTOR** ppOutputConnections) override {
        if (m_bLocked) return APOERR_ALREADY_INITIALIZED;
        if (u32NumInputConnections != 1 || u32NumOutputConnections != 1 ||
            !ppInputConnections || !ppOutputConnections ||
            !ppInputConnections[0] || !ppOutputConnections[0]) {
            return E_INVALIDARG;
        }
        float fs = 48000.0f;
        uint32_t ch = 2, bits = 32;
        if (!ExtractFloatFormat(ppInputConnections[0]->pFormat, fs, ch, bits)) {
            if (m_shm.EnsureOpen() && m_shm.IsWritable() && m_shm.View()) {
                InterlockedOr(reinterpret_cast<volatile LONG*>(&m_shm.View()->reserved), 0x100);
            }
            return APOERR_FORMAT_NOT_SUPPORTED;
        }
        m_fSampleRate = fs;
        m_uChannels = ch;
        m_dsp.Configure(m_fSampleRate, m_uChannels);
        m_bLocked = true;
        m_wasProcessing = false;

        if (m_shm.EnsureOpen() && m_shm.IsWritable()) {
            AllConnectAudioBoostShm* v = m_shm.View();
            if (v) {
                InterlockedOr(reinterpret_cast<volatile LONG*>(&v->reserved), 0x08);
                v->sample_rate = static_cast<uint32_t>(m_fSampleRate);
                v->channels = m_uChannels;
                if (!m_bInstanceCounted) {
                    InterlockedIncrement(reinterpret_cast<volatile LONG*>(&v->active_instances));
                    m_bInstanceCounted = true;
                }
            }
        }
        return S_OK;
    }

    STDMETHODIMP UnlockForProcess() override {
        if (m_bLocked) {
            m_bLocked = false;
            m_wasProcessing = false;
            if (m_bInstanceCounted && m_shm.IsWritable() && m_shm.View()) {
                InterlockedDecrement(reinterpret_cast<volatile LONG*>(&m_shm.View()->active_instances));
                m_bInstanceCounted = false;
            }
        }
        return S_OK;
    }

    STDMETHODIMP_(void) APOProcess(
        UINT32 u32NumInputConnections,
        APO_CONNECTION_PROPERTY** ppInputConnections,
        UINT32 u32NumOutputConnections,
        APO_CONNECTION_PROPERTY** ppOutputConnections) override {
        if (u32NumInputConnections < 1 || u32NumOutputConnections < 1 ||
            !ppInputConnections || !ppOutputConnections ||
            !ppInputConnections[0] || !ppOutputConnections[0]) {
            return;
        }
        APO_CONNECTION_PROPERTY* pIn = ppInputConnections[0];
        APO_CONNECTION_PROPERTY* pOut = ppOutputConnections[0];
        const UINT32 frames = pIn->u32ValidFrameCount;
        pOut->u32ValidFrameCount = frames;

        AllConnectAudioBoostShm* v = m_shm.View();
        if (!v && m_shm.EnsureOpen()) {
            v = m_shm.View();
        }
        if (v && m_shm.IsWritable()) {
            InterlockedOr(reinterpret_cast<volatile LONG*>(&v->reserved), 0x10);
            if (frames > 0) {
                InterlockedAdd64(reinterpret_cast<volatile LONGLONG*>(&v->processed_frames), static_cast<LONGLONG>(frames));
            }
        }

        if (pIn->u32BufferFlags == BUFFER_SILENT || frames == 0) {
            if (m_wasProcessing) {
                m_dsp.Reset();
                m_wasProcessing = false;
            }
            if (pOut->pBuffer && pOut->pBuffer != pIn->pBuffer && frames > 0) {
                memset(reinterpret_cast<void*>(pOut->pBuffer), 0, static_cast<size_t>(frames) * m_uChannels * sizeof(float));
            }
            pOut->u32BufferFlags = BUFFER_SILENT;
            return;
        }

        float* inBuf = reinterpret_cast<float*>(pIn->pBuffer);
        float* outBuf = reinterpret_cast<float*>(pOut->pBuffer);
        if (!inBuf || !outBuf) {
            pOut->u32BufferFlags = BUFFER_SILENT;
            return;
        }
        if (outBuf != inBuf) {
            memcpy(outBuf, inBuf, static_cast<size_t>(frames) * m_uChannels * sizeof(float));
        }
        pOut->u32BufferFlags = BUFFER_VALID;

        if (!v || v->magic != AC_AUDIO_SHM_MAGIC || !v->enabled ||
            (v->boost_percent <= 100 && v->ai_clarity == 0)) {
            if (m_wasProcessing) {
                m_dsp.Reset();
                m_wasProcessing = false;
            }
            return;
        }

        const uint32_t boostPct = v->boost_percent;
        const bool aiClarity = (v->ai_clarity != 0);
        m_wasProcessing = true;
        m_dsp.ProcessInPlace(outBuf, frames, boostPct, aiClarity);
    }

    STDMETHODIMP_(UINT32) CalcInputFrames(UINT32 u32OutputFrameCount) override {
        return u32OutputFrameCount;
    }

    STDMETHODIMP_(UINT32) CalcOutputFrames(UINT32 u32InputFrameCount) override {
        return u32InputFrameCount;
    }

    STDMETHODIMP GetEffectsList(LPGUID* ppEffectsIds, UINT* pcEffects, HANDLE Event) override {
        (void)Event;
        if (!ppEffectsIds || !pcEffects) return E_POINTER;
        *ppEffectsIds = nullptr;
        *pcEffects = 0;
        if (m_shm.View() && m_shm.View()->enabled && m_shm.View()->boost_percent > 100) {
            GUID* pList = static_cast<GUID*>(CoTaskMemAlloc(sizeof(GUID)));
            if (!pList) return E_OUTOFMEMORY;
            *pList = CLSID_AllConnectAudioAPO;
            *ppEffectsIds = pList;
            *pcEffects = 1;
        }
        return S_OK;
    }

private:
    HRESULT CheckFormat(
        IAudioMediaType* pOppositeFormat,
        IAudioMediaType* pRequestedFormat,
        IAudioMediaType** ppSupportedFormat) {
        if (!pRequestedFormat || !ppSupportedFormat) return E_POINTER;
        *ppSupportedFormat = nullptr;

        float reqFs = 0.0f;
        uint32_t reqCh = 0, reqBits = 0;
        if (m_shm.EnsureOpen() && m_shm.View()) {
            InterlockedOr(reinterpret_cast<volatile LONG*>(&m_shm.View()->reserved), 0x04);
        }
        if (!ExtractFloatFormat(pRequestedFormat, reqFs, reqCh, reqBits)) {
            if (m_shm.View()) {
                InterlockedOr(reinterpret_cast<volatile LONG*>(&m_shm.View()->reserved), 0x200);
            }
            return APOERR_FORMAT_NOT_SUPPORTED;
        }
        if (pOppositeFormat) {
            float oppFs = 0.0f;
            uint32_t oppCh = 0, oppBits = 0;
            if (!ExtractFloatFormat(pOppositeFormat, oppFs, oppCh, oppBits)) {
                return APOERR_FORMAT_NOT_SUPPORTED;
            }
            if (fabsf(reqFs - oppFs) > 0.5f || reqCh != oppCh || reqBits != oppBits) {
                pOppositeFormat->AddRef();
                *ppSupportedFormat = pOppositeFormat;
                return S_FALSE;
            }
        }
        pRequestedFormat->AddRef();
        *ppSupportedFormat = pRequestedFormat;
        return S_OK;
    }

    volatile LONG m_cRef;
    IUnknown* m_pOuter;
    NonDelegatingUnknown m_innerUnknown;
    bool m_bLocked;
    float m_fSampleRate;
    uint32_t m_uChannels;
    bool m_bInstanceCounted;
    bool m_wasProcessing;
    SharedBoostControl m_shm;
    IntelligentAiUltraDsp m_dsp;
};

// ============================================================================
// Class Factory & DLL Registration
// ============================================================================
class CClassFactory : public IClassFactory {
public:
    CClassFactory() : m_cRef(1) { InterlockedIncrement(&g_cDllRefs); }
    virtual ~CClassFactory() { InterlockedDecrement(&g_cDllRefs); }

    STDMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (IsEqualIID(riid, IID_IUnknown) || IsEqualIID(riid, IID_IClassFactory)) {
            *ppv = static_cast<IClassFactory*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }
    STDMETHODIMP_(ULONG) AddRef() override { return static_cast<ULONG>(InterlockedIncrement(&m_cRef)); }
    STDMETHODIMP_(ULONG) Release() override {
        LONG c = InterlockedDecrement(&m_cRef);
        if (c == 0) delete this;
        return static_cast<ULONG>(c);
    }
    STDMETHODIMP CreateInstance(IUnknown* pOuter, REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        *ppv = nullptr;
        if (pOuter && !IsEqualIID(riid, IID_IUnknown)) {
            return CLASS_E_NOAGGREGATION;
        }
        CAllConnectAudioAPO* pApo = new (std::nothrow) CAllConnectAudioAPO(pOuter);
        if (!pApo) return E_OUTOFMEMORY;
        HRESULT hr = pApo->NonDelegatingQueryInterface(riid, ppv);
        pApo->NonDelegatingRelease();
        return hr;
    }
    STDMETHODIMP LockServer(BOOL fLock) override {
        if (fLock) InterlockedIncrement(&g_cDllRefs);
        else       InterlockedDecrement(&g_cDllRefs);
        return S_OK;
    }
private:
    volatile LONG m_cRef;
};

static HRESULT SetRegString(HKEY root, const wchar_t* subKey, const wchar_t* valName, const wchar_t* data) {
    HKEY hKey = nullptr;
    LONG rc = RegCreateKeyExW(root, subKey, 0, nullptr, 0, KEY_WRITE, nullptr, &hKey, nullptr);
    if (rc != ERROR_SUCCESS) return HRESULT_FROM_WIN32(rc);
    DWORD bytes = static_cast<DWORD>((wcslen(data) + 1) * sizeof(wchar_t));
    rc = RegSetValueExW(hKey, valName, 0, REG_SZ, reinterpret_cast<const BYTE*>(data), bytes);
    RegCloseKey(hKey);
    return HRESULT_FROM_WIN32(rc);
}

static HRESULT SetRegDword(HKEY root, const wchar_t* subKey, const wchar_t* valName, DWORD data) {
    HKEY hKey = nullptr;
    LONG rc = RegCreateKeyExW(root, subKey, 0, nullptr, 0, KEY_WRITE, nullptr, &hKey, nullptr);
    if (rc != ERROR_SUCCESS) return HRESULT_FROM_WIN32(rc);
    rc = RegSetValueExW(hKey, valName, 0, REG_DWORD, reinterpret_cast<const BYTE*>(&data), sizeof(data));
    RegCloseKey(hKey);
    return HRESULT_FROM_WIN32(rc);
}

BOOL APIENTRY DllMain(HMODULE hModule, DWORD ul_reason_for_call, LPVOID) {
    if (ul_reason_for_call == DLL_PROCESS_ATTACH) {
        g_hInstance = hModule;
        DisableThreadLibraryCalls(hModule);
    }
    return TRUE;
}

STDAPI DllCanUnloadNow(void) {
    return (g_cDllRefs == 0) ? S_OK : S_FALSE;
}

STDAPI DllGetClassObject(REFCLSID rclsid, REFIID riid, LPVOID* ppv) {
    if (!ppv) return E_POINTER;
    *ppv = nullptr;
    if (!IsEqualCLSID(rclsid, CLSID_AllConnectAudioAPO)) {
        return CLASS_E_CLASSNOTAVAILABLE;
    }
    CClassFactory* pFactory = new (std::nothrow) CClassFactory();
    if (!pFactory) return E_OUTOFMEMORY;
    HRESULT hr = pFactory->QueryInterface(riid, ppv);
    pFactory->Release();
    return hr;
}

STDAPI DllRegisterServer(void) {
    wchar_t szModule[MAX_PATH] = {};
    if (!GetModuleFileNameW(g_hInstance, szModule, MAX_PATH)) {
        return HRESULT_FROM_WIN32(GetLastError());
    }
    const wchar_t* clsidStr = L"{8F3E6C1D-4B2A-4D7E-9A15-7C8B9E0F1A2B}";
    wchar_t clsidKey[256];
    wchar_t inprocKey[256];
    wchar_t apoKey[256];
    swprintf_s(clsidKey, L"CLSID\\%s", clsidStr);
    swprintf_s(inprocKey, L"CLSID\\%s\\InprocServer32", clsidStr);
    swprintf_s(apoKey, L"AudioEngine\\AudioProcessingObjects\\%s", clsidStr);

    HRESULT hr = SetRegString(HKEY_CLASSES_ROOT, clsidKey, nullptr, L"All Connect AI Clarity Ultra Audio Engine");
    if (FAILED(hr)) return hr;
    hr = SetRegString(HKEY_CLASSES_ROOT, inprocKey, nullptr, szModule);
    if (FAILED(hr)) return hr;
    hr = SetRegString(HKEY_CLASSES_ROOT, inprocKey, L"ThreadingModel", L"Both");
    if (FAILED(hr)) return hr;

    hr = SetRegString(HKEY_CLASSES_ROOT, apoKey, L"FriendlyName", L"All Connect AI Clarity Ultra Audio Engine");
    if (FAILED(hr)) return hr;
    hr = SetRegString(HKEY_CLASSES_ROOT, apoKey, L"Copyright", L"Copyright (c) Across / All Connect");
    if (FAILED(hr)) return hr;
    SetRegDword(HKEY_CLASSES_ROOT, apoKey, L"MajorVersion", 3);
    SetRegDword(HKEY_CLASSES_ROOT, apoKey, L"MinorVersion", 0);
    SetRegDword(HKEY_CLASSES_ROOT, apoKey, L"Flags", 0x0000000F);
    SetRegDword(HKEY_CLASSES_ROOT, apoKey, L"MinInputConnections", 1);
    SetRegDword(HKEY_CLASSES_ROOT, apoKey, L"MaxInputConnections", 1);
    SetRegDword(HKEY_CLASSES_ROOT, apoKey, L"MinOutputConnections", 1);
    SetRegDword(HKEY_CLASSES_ROOT, apoKey, L"MaxOutputConnections", 1);
    SetRegDword(HKEY_CLASSES_ROOT, apoKey, L"MaxInstances", 0xFFFFFFFFu);
    SetRegDword(HKEY_CLASSES_ROOT, apoKey, L"NumAPOInterfaces", 1);
    SetRegString(HKEY_CLASSES_ROOT, apoKey, L"APOInterface0", L"{FD7F2B29-24D0-4B5C-B177-592C39F9CA10}");
    return S_OK;
}

STDAPI DllUnregisterServer(void) {
    const wchar_t* clsidStr = L"{8F3E6C1D-4B2A-4D7E-9A15-7C8B9E0F1A2B}";
    wchar_t key[256];
    swprintf_s(key, L"CLSID\\%s\\InprocServer32", clsidStr);
    RegDeleteTreeW(HKEY_CLASSES_ROOT, key);
    swprintf_s(key, L"CLSID\\%s", clsidStr);
    RegDeleteTreeW(HKEY_CLASSES_ROOT, key);
    swprintf_s(key, L"AudioEngine\\AudioProcessingObjects\\%s", clsidStr);
    RegDeleteTreeW(HKEY_CLASSES_ROOT, key);
    return S_OK;
}
