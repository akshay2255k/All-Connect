#pragma once

#include <windows.h>
#include <stdint.h>

// {A11C0002-7D2B-4E91-9A4C-AC0000000002}
static const CLSID CLSID_AllConnectUnlock = {
    0xA11C0002, 0x7D2B, 0x4E91, { 0x9A, 0x4C, 0xAC, 0x00, 0x00, 0x00, 0x00, 0x02 }
};

#define AC_UNLOCK_CLSID_STR   L"{A11C0002-7D2B-4E91-9A4C-AC0000000002}"
#define AC_UNLOCK_PIPE_NAME   L"\\\\.\\pipe\\AllConnectUnlockPipe"
#define AC_UNLOCK_PIPE_MAGIC  0x4143554Cu  // 'ACUL'
#define AC_UNLOCK_PIPE_VER    1u

#pragma pack(push, 1)
typedef struct _AC_UNLOCK_PIPE_HEADER {
    uint32_t magic;
    uint16_t version;
    uint16_t domain_chars;
    uint16_t username_chars;
    uint16_t password_chars;
} AC_UNLOCK_PIPE_HEADER;
#pragma pack(pop)
