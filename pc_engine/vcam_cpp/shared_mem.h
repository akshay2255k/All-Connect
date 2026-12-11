#pragma once
#include <windows.h>
#include <stdint.h>

#define AC_VCAM_SHM_NAME_GLOBAL L"Global\\AllConnectVCamMem"
#define AC_VCAM_SHM_NAME_LOCAL  L"Local\\AllConnectVCamMem"
#define AC_VCAM_MAGIC           0x4143564Du
#define AC_VCAM_VERSION         1u
#define AC_VCAM_WIDTH           1280u
#define AC_VCAM_HEIGHT          720u
#define AC_VCAM_FPS             30u
#define AC_VCAM_RGB_BYTES       (AC_VCAM_WIDTH * AC_VCAM_HEIGHT * 3u)
#define AC_VCAM_NV12_BYTES      (AC_VCAM_WIDTH * AC_VCAM_HEIGHT * 3u / 2u)

// CLSID: {A11C0001-7D2B-4E91-9A4C-AC0000000001}
// {A11C0001-7D2B-4E91-9A4C-AC0000000001}
static const GUID CLSID_AllConnectVCam = {
    0xA11C0001, 0x7D2B, 0x4E91, { 0x9A, 0x4C, 0xAC, 0x00, 0x00, 0x00, 0x00, 0x01 }
};

#pragma pack(push, 1)
struct AllConnectVCamShm {
    uint32_t magic;
    uint32_t version;
    volatile LONG stream_active;   // 1 = FrameServer started stream, 0 = stopped
    volatile LONG phone_online;    // 1 = phone connected & enabled
    volatile LONG frame_seq;       // incremented every time Python writes rgb_data
    uint32_t width;                // 1280
    uint32_t height;               // 720
    uint32_t fps;                  // 30
    uint32_t rotation;             // 0, 90, 180, 270
    volatile LONG lock_flag;       // lightweight spinlock (0/1)
    uint64_t last_frame_ms;        // GetTickCount64() from Python
    uint8_t  rgb_data[AC_VCAM_RGB_BYTES];
};
#pragma pack(pop)
