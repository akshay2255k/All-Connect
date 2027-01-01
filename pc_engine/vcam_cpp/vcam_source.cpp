#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <unknwn.h>
#include <mfapi.h>
#include <mfidl.h>
#include <mferror.h>
#include <mfobjects.h>
#include <mfvirtualcamera.h>
#include <ks.h>
#include <ksproxy.h>
#include <ksmedia.h>
#include <sddl.h>
#include <initguid.h>
#include <new>
#include <vector>
#include <algorithm>
#include <cstdio>

#include "shared_mem.h"

#pragma comment(lib, "mf.lib")
#pragma comment(lib, "mfplat.lib")
#pragma comment(lib, "mfuuid.lib")
#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "oleaut32.lib")
#pragma comment(lib, "advapi32.lib")
#pragma comment(lib, "user32.lib")
#pragma comment(lib, "gdi32.lib")

// ============================================================
// Global DLL Module / COM Lock Count
// ============================================================
static HMODULE g_hModule = nullptr;
static volatile LONG g_cRefModule = 0;

static void DllAddRef() { InterlockedIncrement(&g_cRefModule); }
static void DllRelease() { InterlockedDecrement(&g_cRefModule); }

// ============================================================
// Fast BT.601 RGB24 -> NV12 Conversion
// ============================================================
static inline uint8_t ClampU8(int v) {
    return (v < 0) ? 0 : ((v > 255) ? 255 : (uint8_t)v);
}

static void ConvertRgb24ToNv12(const uint8_t* rgb, uint8_t* nv12, int w, int h) {
    uint8_t* yPlane = nv12;
    uint8_t* uvPlane = nv12 + (w * h);
    const int stride = w * 3;

    for (int y = 0; y < h; y += 2) {
        const uint8_t* row0 = rgb + y * stride;
        const uint8_t* row1 = rgb + (y + 1) * stride;
        uint8_t* yRow0 = yPlane + y * w;
        uint8_t* yRow1 = yPlane + (y + 1) * w;
        uint8_t* uvRow = uvPlane + (y / 2) * w;

        for (int x = 0; x < w; x += 2) {
            const uint8_t* p00 = row0 + x * 3;
            const uint8_t* p01 = p00 + 3;
            const uint8_t* p10 = row1 + x * 3;
            const uint8_t* p11 = p10 + 3;

            int r00 = p00[0], g00 = p00[1], b00 = p00[2];
            int r01 = p01[0], g01 = p01[1], b01 = p01[2];
            int r10 = p10[0], g10 = p10[1], b10 = p10[2];
            int r11 = p11[0], g11 = p11[1], b11 = p11[2];

            yRow0[x]     = ClampU8(((66 * r00 + 129 * g00 + 25 * b00 + 128) >> 8) + 16);
            yRow0[x + 1] = ClampU8(((66 * r01 + 129 * g01 + 25 * b01 + 128) >> 8) + 16);
            yRow1[x]     = ClampU8(((66 * r10 + 129 * g10 + 25 * b10 + 128) >> 8) + 16);
            yRow1[x + 1] = ClampU8(((66 * r11 + 129 * g11 + 25 * b11 + 128) >> 8) + 16);

            int avgR = (r00 + r01 + r10 + r11 + 2) >> 2;
            int avgG = (g00 + g01 + g10 + g11 + 2) >> 2;
            int avgB = (b00 + b01 + b10 + b11 + 2) >> 2;

            uvRow[x]     = ClampU8(((-38 * avgR - 74 * avgG + 112 * avgB + 128) >> 8) + 128);
            uvRow[x + 1] = ClampU8(((112 * avgR - 94 * avgG - 18 * avgB + 128) >> 8) + 128);
        }
    }
}

// ============================================================
// Build Dark Placeholder Frame in NV12 using Windows GDI
// ============================================================
static void BuildPlaceholderNv12(std::vector<uint8_t>& outNv12) {
    outNv12.resize(AC_VCAM_NV12_BYTES);
    const int w = (int)AC_VCAM_WIDTH;
    const int h = (int)AC_VCAM_HEIGHT;

    std::vector<uint8_t> rgb(AC_VCAM_RGB_BYTES, 0);

    HDC screenDc = GetDC(nullptr);
    HDC memDc = CreateCompatibleDC(screenDc);
    BITMAPINFO bmi = {};
    bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = w;
    bmi.bmiHeader.biHeight = -h; // top-down
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 24;
    bmi.bmiHeader.biCompression = BI_RGB;

    void* pBits = nullptr;
    HBITMAP hBmp = CreateDIBSection(memDc, &bmi, DIB_RGB_COLORS, &pBits, nullptr, 0);
    if (hBmp && pBits) {
        HGDIOBJ oldBmp = SelectObject(memDc, hBmp);

        RECT rc = { 0, 0, w, h };
        HBRUSH bgBrush = CreateSolidBrush(RGB(11, 16, 27));
        FillRect(memDc, &rc, bgBrush);
        DeleteObject(bgBrush);

        // Subtle teal border frame
        HPEN pen = CreatePen(PS_SOLID, 3, RGB(0, 210, 184));
        HGDIOBJ oldPen = SelectObject(memDc, pen);
        HGDIOBJ oldBrush = SelectObject(memDc, GetStockObject(NULL_BRUSH));
        RoundRect(memDc, w / 2 - 280, h / 2 - 110, w / 2 + 280, h / 2 + 110, 28, 28);
        SelectObject(memDc, oldBrush);
        SelectObject(memDc, oldPen);
        DeleteObject(pen);

        SetBkMode(memDc, TRANSPARENT);

        HFONT titleFont = CreateFontW(
            44, 0, 0, 0, FW_BOLD, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
            OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
            DEFAULT_PITCH | FF_SWISS, L"Segoe UI"
        );
        HFONT subFont = CreateFontW(
            24, 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE, DEFAULT_CHARSET,
            OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, CLEARTYPE_QUALITY,
            DEFAULT_PITCH | FF_SWISS, L"Segoe UI"
        );

        HGDIOBJ oldFont = SelectObject(memDc, titleFont);
        SetTextColor(memDc, RGB(0, 210, 184));
        RECT rcTitle = { 0, h / 2 - 72, w, h / 2 - 10 };
        DrawTextW(memDc, L"ALL CONNECT", -1, &rcTitle, DT_CENTER | DT_VCENTER | DT_SINGLELINE);

        SelectObject(memDc, subFont);
        SetTextColor(memDc, RGB(220, 230, 242));
        RECT rcSub = { 0, h / 2 + 4, w, h / 2 + 64 };
        DrawTextW(memDc, L"Waiting for Phone Camera...", -1, &rcSub, DT_CENTER | DT_VCENTER | DT_SINGLELINE);

        SelectObject(memDc, oldFont);
        DeleteObject(titleFont);
        DeleteObject(subFont);

        GdiFlush();

        // DIB 24-bit is BGR; swap to RGB cleanly
        const uint8_t* src = (const uint8_t*)pBits;
        for (size_t i = 0; i < AC_VCAM_WIDTH * AC_VCAM_HEIGHT; ++i) {
            rgb[i * 3 + 0] = src[i * 3 + 2];
            rgb[i * 3 + 1] = src[i * 3 + 1];
            rgb[i * 3 + 2] = src[i * 3 + 0];
        }

        SelectObject(memDc, oldBmp);
        DeleteObject(hBmp);
    }
    DeleteDC(memDc);
    if (screenDc) ReleaseDC(nullptr, screenDc);

    ConvertRgb24ToNv12(rgb.data(), outNv12.data(), w, h);
}

// ============================================================
// Shared Memory Bridge Manager (with LocalService + User DACL)
// ============================================================
class ShmBridge {
public:
    ShmBridge() = default;
    ~ShmBridge() { Close(); }

    bool EnsureOpen() {
        if (m_view != nullptr) return true;

        // Allow FrameServer (LocalService), SYSTEM, Authenticated Users, and Everyone read+write
        PSECURITY_DESCRIPTOR pSd = nullptr;
        SECURITY_ATTRIBUTES sa = {};
        sa.nLength = sizeof(sa);
        sa.bInheritHandle = FALSE;
        BOOL hasSd = ConvertStringSecurityDescriptorToSecurityDescriptorW(
            L"D:(A;;GA;;;WD)(A;;GA;;;SY)(A;;GA;;;LS)(A;;GA;;;AU)",
            SDDL_REVISION_1,
            &pSd,
            nullptr
        );
        if (hasSd) {
            sa.lpSecurityDescriptor = pSd;
        }

        const DWORD size = sizeof(AllConnectVCamShm);
        m_hMap = CreateFileMappingW(
            INVALID_HANDLE_VALUE,
            hasSd ? &sa : nullptr,
            PAGE_READWRITE,
            0,
            size,
            AC_VCAM_SHM_NAME_GLOBAL
        );
        if (!m_hMap) {
            m_hMap = OpenFileMappingW(FILE_MAP_ALL_ACCESS, FALSE, AC_VCAM_SHM_NAME_GLOBAL);
        }
        if (!m_hMap) {
            m_hMap = CreateFileMappingW(
                INVALID_HANDLE_VALUE,
                hasSd ? &sa : nullptr,
                PAGE_READWRITE,
                0,
                size,
                AC_VCAM_SHM_NAME_LOCAL
            );
        }

        if (pSd) LocalFree(pSd);
        if (!m_hMap) return false;

        m_view = (AllConnectVCamShm*)MapViewOfFile(m_hMap, FILE_MAP_ALL_ACCESS, 0, 0, size);
        if (!m_view) {
            CloseHandle(m_hMap);
            m_hMap = nullptr;
            return false;
        }

        if (!m_hMutex) {
            PSECURITY_DESCRIPTOR pMSd = nullptr;
            SECURITY_ATTRIBUTES msa = {};
            msa.nLength = sizeof(msa);
            msa.bInheritHandle = FALSE;
            BOOL hasMSd = ConvertStringSecurityDescriptorToSecurityDescriptorW(
                L"D:(A;;GA;;;WD)(A;;GA;;;SY)(A;;GA;;;LS)(A;;GA;;;AU)",
                SDDL_REVISION_1,
                &pMSd,
                nullptr
            );
            if (hasMSd) msa.lpSecurityDescriptor = pMSd;
            m_hMutex = CreateMutexW(hasMSd ? &msa : nullptr, FALSE, L"Global\\AllConnectVCamMutex");
            if (!m_hMutex) {
                m_hMutex = OpenMutexW(MUTEX_ALL_ACCESS, FALSE, L"Global\\AllConnectVCamMutex");
            }
            if (!m_hMutex) {
                m_hMutex = CreateMutexW(hasMSd ? &msa : nullptr, FALSE, L"Local\\AllConnectVCamMutex");
            }
            if (pMSd) LocalFree(pMSd);
        }

        if (m_view->magic != AC_VCAM_MAGIC || m_view->version != AC_VCAM_VERSION) {
            ZeroMemory((void*)m_view, sizeof(AllConnectVCamShm));
            m_view->magic = AC_VCAM_MAGIC;
            m_view->version = AC_VCAM_VERSION;
            m_view->width = AC_VCAM_WIDTH;
            m_view->height = AC_VCAM_HEIGHT;
            m_view->fps = AC_VCAM_FPS;
        }
        return true;
    }

    void SetStreamActive(bool active) {
        if (!EnsureOpen()) return;
        if (active) {
            InterlockedIncrement(&m_activeStreams);
            InterlockedExchange(&m_view->stream_active, 1);
        } else {
            LONG rem = InterlockedDecrement(&m_activeStreams);
            if (rem <= 0) {
                InterlockedExchange(&m_activeStreams, 0);
                InterlockedExchange(&m_view->stream_active, 0);
            }
        }
    }

    bool TryCopyLiveRgbFrame(std::vector<uint8_t>& rgbOut) {
        if (!EnsureOpen()) return false;
        if (m_view->magic != AC_VCAM_MAGIC) return false;
        if (m_view->frame_seq <= 0) return false;
        ULONGLONG now = GetTickCount64();
        if (now > m_view->last_frame_ms && (now - m_view->last_frame_ms) > 2500ULL) {
            return false;
        }

        // Synchronize SHM frame read via Named Mutex (5ms timeout, safe WAIT_ABANDONED handling)
        if (m_hMutex) {
            DWORD wr = WaitForSingleObject(m_hMutex, 5);
            if (wr != WAIT_OBJECT_0 && wr != WAIT_ABANDONED) {
                return false;
            }
            rgbOut.resize(AC_VCAM_RGB_BYTES);
            memcpy(rgbOut.data(), (const void*)m_view->rgb_data, AC_VCAM_RGB_BYTES);
            ReleaseMutex(m_hMutex);
            return true;
        }

        // Fallback if mutex could not be created
        bool locked = false;
        for (int i = 0; i < 64; ++i) {
            if (InterlockedCompareExchange(&m_view->lock_flag, 1, 0) == 0) {
                locked = true;
                break;
            }
            YieldProcessor();
        }
        if (!locked) return false;

        rgbOut.resize(AC_VCAM_RGB_BYTES);
        memcpy(rgbOut.data(), (const void*)m_view->rgb_data, AC_VCAM_RGB_BYTES);
        InterlockedExchange(&m_view->lock_flag, 0);
        return true;
    }

    void Close() {
        if (m_view) {
            InterlockedExchange(&m_view->stream_active, 0);
            UnmapViewOfFile((const void*)m_view);
            m_view = nullptr;
        }
        if (m_hMap) {
            CloseHandle(m_hMap);
            m_hMap = nullptr;
        }
        if (m_hMutex) {
            CloseHandle(m_hMutex);
            m_hMutex = nullptr;
        }
    }

private:
    HANDLE m_hMap = nullptr;
    HANDLE m_hMutex = nullptr;
    AllConnectVCamShm* m_view = nullptr;
    volatile LONG m_activeStreams = 0;
};

// Forward declarations
class VCamSource;

// ============================================================
// IMFMediaStream2 Implementation
// ============================================================
class VCamStream : public IMFMediaStream2 {
public:
    VCamStream(VCamSource* source, IMFStreamDescriptor* sd, ShmBridge* shm);
    ~VCamStream();

    // IUnknown
    IFACEMETHODIMP QueryInterface(REFIID riid, void** ppv) override;
    IFACEMETHODIMP_(ULONG) AddRef() override;
    IFACEMETHODIMP_(ULONG) Release() override;

    // IMFMediaEventGenerator
    IFACEMETHODIMP GetEvent(DWORD dwFlags, IMFMediaEvent** ppEvent) override;
    IFACEMETHODIMP BeginGetEvent(IMFAsyncCallback* pCallback, IUnknown* punkState) override;
    IFACEMETHODIMP EndGetEvent(IMFAsyncResult* pResult, IMFMediaEvent** ppEvent) override;
    IFACEMETHODIMP QueueEvent(MediaEventType met, REFGUID guidExtendedType, HRESULT hrStatus, const PROPVARIANT* pvValue) override;

    // IMFMediaStream
    IFACEMETHODIMP GetMediaSource(IMFMediaSource** ppMediaSource) override;
    IFACEMETHODIMP GetStreamDescriptor(IMFStreamDescriptor** ppStreamDescriptor) override;
    IFACEMETHODIMP RequestSample(IUnknown* pToken) override;

    // IMFMediaStream2
    IFACEMETHODIMP SetStreamState(MF_STREAM_STATE state) override;
    IFACEMETHODIMP GetStreamState(MF_STREAM_STATE* pState) override;

    HRESULT StartStream(const PROPVARIANT* pvarStartPosition);
    HRESULT StopStream();
    HRESULT ShutdownStream();

private:
    HRESULT CreateSampleAndSend(IUnknown* pToken);

    volatile LONG m_cRef = 1;
    CRITICAL_SECTION m_cs;
    VCamSource* m_source = nullptr; // non-owning back-pointer cleared on Shutdown
    IMFStreamDescriptor* m_sd = nullptr;
    IMFMediaEventQueue* m_eventQueue = nullptr;
    ShmBridge* m_shm = nullptr;
    MF_STREAM_STATE m_state = MF_STREAM_STATE_STOPPED;
    bool m_shutdown = false;
    bool m_streamActiveReported = false;
    std::vector<uint8_t> m_placeholderNv12;
    std::vector<uint8_t> m_scratchRgb;
    ULONGLONG m_lastSampleTick = 0;
};

// ============================================================
// IMFMediaSourceEx + IMFActivate + IMFGetService + IKsControl
// ============================================================
class VCamSource : public IMFMediaSourceEx,
                   public IMFActivate,
                   public IMFGetService,
                   public IKsControl {
public:
    VCamSource();
    ~VCamSource();

    HRESULT Initialize();

    // IUnknown
    IFACEMETHODIMP QueryInterface(REFIID riid, void** ppv) override;
    IFACEMETHODIMP_(ULONG) AddRef() override;
    IFACEMETHODIMP_(ULONG) Release() override;

    // IMFAttributes (via IMFActivate -> IMFAttributes)
    IFACEMETHODIMP GetItem(REFGUID guidKey, PROPVARIANT* pValue) override { return m_attrs->GetItem(guidKey, pValue); }
    IFACEMETHODIMP GetItemType(REFGUID guidKey, MF_ATTRIBUTE_TYPE* pType) override { return m_attrs->GetItemType(guidKey, pType); }
    IFACEMETHODIMP CompareItem(REFGUID guidKey, REFPROPVARIANT Value, BOOL* pbResult) override { return m_attrs->CompareItem(guidKey, Value, pbResult); }
    IFACEMETHODIMP Compare(IMFAttributes* pTheirs, MF_ATTRIBUTES_MATCH_TYPE MatchType, BOOL* pbResult) override { return m_attrs->Compare(pTheirs, MatchType, pbResult); }
    IFACEMETHODIMP GetUINT32(REFGUID guidKey, UINT32* punValue) override { return m_attrs->GetUINT32(guidKey, punValue); }
    IFACEMETHODIMP GetUINT64(REFGUID guidKey, UINT64* punValue) override { return m_attrs->GetUINT64(guidKey, punValue); }
    IFACEMETHODIMP GetDouble(REFGUID guidKey, double* pfValue) override { return m_attrs->GetDouble(guidKey, pfValue); }
    IFACEMETHODIMP GetGUID(REFGUID guidKey, GUID* pguidValue) override { return m_attrs->GetGUID(guidKey, pguidValue); }
    IFACEMETHODIMP GetStringLength(REFGUID guidKey, UINT32* pcchLength) override { return m_attrs->GetStringLength(guidKey, pcchLength); }
    IFACEMETHODIMP GetString(REFGUID guidKey, LPWSTR pwszValue, UINT32 cchBufSize, UINT32* pcchLength) override { return m_attrs->GetString(guidKey, pwszValue, cchBufSize, pcchLength); }
    IFACEMETHODIMP GetAllocatedString(REFGUID guidKey, LPWSTR* ppwszValue, UINT32* pcchLength) override { return m_attrs->GetAllocatedString(guidKey, ppwszValue, pcchLength); }
    IFACEMETHODIMP GetBlobSize(REFGUID guidKey, UINT32* pcbBlobSize) override { return m_attrs->GetBlobSize(guidKey, pcbBlobSize); }
    IFACEMETHODIMP GetBlob(REFGUID guidKey, UINT8* pBuf, UINT32 cbBufSize, UINT32* pcbBlobSize) override { return m_attrs->GetBlob(guidKey, pBuf, cbBufSize, pcbBlobSize); }
    IFACEMETHODIMP GetAllocatedBlob(REFGUID guidKey, UINT8** ppBuf, UINT32* pcbSize) override { return m_attrs->GetAllocatedBlob(guidKey, ppBuf, pcbSize); }
    IFACEMETHODIMP GetUnknown(REFGUID guidKey, REFIID riid, LPVOID* ppv) override { return m_attrs->GetUnknown(guidKey, riid, ppv); }
    IFACEMETHODIMP SetItem(REFGUID guidKey, REFPROPVARIANT Value) override { return m_attrs->SetItem(guidKey, Value); }
    IFACEMETHODIMP DeleteItem(REFGUID guidKey) override { return m_attrs->DeleteItem(guidKey); }
    IFACEMETHODIMP DeleteAllItems() override { return m_attrs->DeleteAllItems(); }
    IFACEMETHODIMP SetUINT32(REFGUID guidKey, UINT32 unValue) override { return m_attrs->SetUINT32(guidKey, unValue); }
    IFACEMETHODIMP SetUINT64(REFGUID guidKey, UINT64 unValue) override { return m_attrs->SetUINT64(guidKey, unValue); }
    IFACEMETHODIMP SetDouble(REFGUID guidKey, double fValue) override { return m_attrs->SetDouble(guidKey, fValue); }
    IFACEMETHODIMP SetGUID(REFGUID guidKey, REFGUID guidValue) override { return m_attrs->SetGUID(guidKey, guidValue); }
    IFACEMETHODIMP SetString(REFGUID guidKey, LPCWSTR wszValue) override { return m_attrs->SetString(guidKey, wszValue); }
    IFACEMETHODIMP SetBlob(REFGUID guidKey, const UINT8* pBuf, UINT32 cbBufSize) override { return m_attrs->SetBlob(guidKey, pBuf, cbBufSize); }
    IFACEMETHODIMP SetUnknown(REFGUID guidKey, IUnknown* pUnknown) override { return m_attrs->SetUnknown(guidKey, pUnknown); }
    IFACEMETHODIMP LockStore() override { return m_attrs->LockStore(); }
    IFACEMETHODIMP UnlockStore() override { return m_attrs->UnlockStore(); }
    IFACEMETHODIMP GetCount(UINT32* pcItems) override { return m_attrs->GetCount(pcItems); }
    IFACEMETHODIMP GetItemByIndex(UINT32 unIndex, GUID* pguidKey, PROPVARIANT* pValue) override { return m_attrs->GetItemByIndex(unIndex, pguidKey, pValue); }
    IFACEMETHODIMP CopyAllItems(IMFAttributes* pDest) override { return m_attrs->CopyAllItems(pDest); }

    // IMFActivate
    IFACEMETHODIMP ActivateObject(REFIID riid, void** ppv) override;
    IFACEMETHODIMP ShutdownObject() override;
    IFACEMETHODIMP DetachObject() override;

    // IMFMediaEventGenerator
    IFACEMETHODIMP GetEvent(DWORD dwFlags, IMFMediaEvent** ppEvent) override;
    IFACEMETHODIMP BeginGetEvent(IMFAsyncCallback* pCallback, IUnknown* punkState) override;
    IFACEMETHODIMP EndGetEvent(IMFAsyncResult* pResult, IMFMediaEvent** ppEvent) override;
    IFACEMETHODIMP QueueEvent(MediaEventType met, REFGUID guidExtendedType, HRESULT hrStatus, const PROPVARIANT* pvValue) override;

    // IMFMediaSource
    IFACEMETHODIMP GetCharacteristics(DWORD* pdwCharacteristics) override;
    IFACEMETHODIMP CreatePresentationDescriptor(IMFPresentationDescriptor** ppPresentationDescriptor) override;
    IFACEMETHODIMP Start(IMFPresentationDescriptor* pPresentationDescriptor, const GUID* pguidTimeFormat, const PROPVARIANT* pvarStartPosition) override;
    IFACEMETHODIMP Stop() override;
    IFACEMETHODIMP Pause() override;
    IFACEMETHODIMP Shutdown() override;

    // IMFMediaSourceEx
    IFACEMETHODIMP GetSourceAttributes(IMFAttributes** ppAttributes) override;
    IFACEMETHODIMP GetStreamAttributes(DWORD dwStreamIdentifier, IMFAttributes** ppAttributes) override;
    IFACEMETHODIMP SetD3DManager(IUnknown* pManager) override;

    // IMFGetService
    IFACEMETHODIMP GetService(REFGUID guidService, REFIID riid, LPVOID* ppvObject) override;

    // IKsControl
    IFACEMETHODIMP KsProperty(PKSPROPERTY Property, ULONG PropertyLength, LPVOID PropertyData, ULONG DataLength, ULONG* BytesReturned) override;
    IFACEMETHODIMP KsMethod(PKSMETHOD Method, ULONG MethodLength, LPVOID MethodData, ULONG DataLength, ULONG* BytesReturned) override;
    IFACEMETHODIMP KsEvent(PKSEVENT Event, ULONG EventLength, LPVOID EventData, ULONG DataLength, ULONG* BytesReturned) override;

private:
    volatile LONG m_cRef = 1;
    CRITICAL_SECTION m_cs;
    IMFAttributes* m_attrs = nullptr;
    IMFAttributes* m_streamAttrs = nullptr;
    IMFPresentationDescriptor* m_pd = nullptr;
    IMFMediaEventQueue* m_eventQueue = nullptr;
    VCamStream* m_stream = nullptr;
    ShmBridge m_shm;
    bool m_shutdown = false;
};

// ============================================================
// VCamStream Implementation
// ============================================================
VCamStream::VCamStream(VCamSource* source, IMFStreamDescriptor* sd, ShmBridge* shm)
    : m_source(source), m_sd(sd), m_shm(shm) {
    DllAddRef();
    InitializeCriticalSection(&m_cs);
    if (m_source) static_cast<IMFMediaSourceEx*>(m_source)->AddRef();
    if (m_sd) m_sd->AddRef();
    MFCreateEventQueue(&m_eventQueue);
    BuildPlaceholderNv12(m_placeholderNv12);
}

VCamStream::~VCamStream() {
    if (m_streamActiveReported && m_shm) {
        m_shm->SetStreamActive(false);
        m_streamActiveReported = false;
    }
    if (m_eventQueue) m_eventQueue->Release();
    if (m_sd) m_sd->Release();
    if (m_source) {
        static_cast<IMFMediaSourceEx*>(m_source)->Release();
        m_source = nullptr;
    }
    DeleteCriticalSection(&m_cs);
    DllRelease();
}

IFACEMETHODIMP VCamStream::QueryInterface(REFIID riid, void** ppv) {
    if (!ppv) return E_POINTER;
    if (riid == IID_IUnknown || riid == IID_IMFMediaEventGenerator ||
        riid == IID_IMFMediaStream || riid == IID_IMFMediaStream2) {
        *ppv = static_cast<IMFMediaStream2*>(this);
        AddRef();
        return S_OK;
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
}

IFACEMETHODIMP_(ULONG) VCamStream::AddRef() {
    return (ULONG)InterlockedIncrement(&m_cRef);
}

IFACEMETHODIMP_(ULONG) VCamStream::Release() {
    ULONG count = (ULONG)InterlockedDecrement(&m_cRef);
    if (count == 0) delete this;
    return count;
}

IFACEMETHODIMP VCamStream::GetEvent(DWORD dwFlags, IMFMediaEvent** ppEvent) {
    EnterCriticalSection(&m_cs);
    HRESULT hr = m_shutdown ? MF_E_SHUTDOWN : m_eventQueue->GetEvent(dwFlags, ppEvent);
    LeaveCriticalSection(&m_cs);
    return hr;
}

IFACEMETHODIMP VCamStream::BeginGetEvent(IMFAsyncCallback* pCallback, IUnknown* punkState) {
    EnterCriticalSection(&m_cs);
    HRESULT hr = m_shutdown ? MF_E_SHUTDOWN : m_eventQueue->BeginGetEvent(pCallback, punkState);
    LeaveCriticalSection(&m_cs);
    return hr;
}

IFACEMETHODIMP VCamStream::EndGetEvent(IMFAsyncResult* pResult, IMFMediaEvent** ppEvent) {
    EnterCriticalSection(&m_cs);
    HRESULT hr = m_shutdown ? MF_E_SHUTDOWN : m_eventQueue->EndGetEvent(pResult, ppEvent);
    LeaveCriticalSection(&m_cs);
    return hr;
}

IFACEMETHODIMP VCamStream::QueueEvent(MediaEventType met, REFGUID guidExtendedType, HRESULT hrStatus, const PROPVARIANT* pvValue) {
    EnterCriticalSection(&m_cs);
    HRESULT hr = m_shutdown ? MF_E_SHUTDOWN : m_eventQueue->QueueEventParamVar(met, guidExtendedType, hrStatus, pvValue);
    LeaveCriticalSection(&m_cs);
    return hr;
}

IFACEMETHODIMP VCamStream::GetMediaSource(IMFMediaSource** ppMediaSource) {
    if (!ppMediaSource) return E_POINTER;
    EnterCriticalSection(&m_cs);
    if (m_shutdown || !m_source) {
        LeaveCriticalSection(&m_cs);
        return MF_E_SHUTDOWN;
    }
    *ppMediaSource = static_cast<IMFMediaSource*>(m_source);
    (*ppMediaSource)->AddRef();
    LeaveCriticalSection(&m_cs);
    return S_OK;
}

IFACEMETHODIMP VCamStream::GetStreamDescriptor(IMFStreamDescriptor** ppStreamDescriptor) {
    if (!ppStreamDescriptor) return E_POINTER;
    EnterCriticalSection(&m_cs);
    if (m_shutdown || !m_sd) {
        LeaveCriticalSection(&m_cs);
        return MF_E_SHUTDOWN;
    }
    *ppStreamDescriptor = m_sd;
    m_sd->AddRef();
    LeaveCriticalSection(&m_cs);
    return S_OK;
}

HRESULT VCamStream::StartStream(const PROPVARIANT* pvarStartPosition) {
    bool notifyActive = false;
    EnterCriticalSection(&m_cs);
    if (m_shutdown) {
        LeaveCriticalSection(&m_cs);
        return MF_E_SHUTDOWN;
    }
    m_state = MF_STREAM_STATE_RUNNING;
    m_lastSampleTick = 0;
    if (!m_streamActiveReported) {
        m_streamActiveReported = true;
        notifyActive = true;
    }
    HRESULT hr = m_eventQueue->QueueEventParamVar(MEStreamStarted, GUID_NULL, S_OK, pvarStartPosition);
    LeaveCriticalSection(&m_cs);
    if (notifyActive && m_shm) {
        m_shm->SetStreamActive(true);
    }
    return hr;
}

HRESULT VCamStream::StopStream() {
    bool notifyInactive = false;
    EnterCriticalSection(&m_cs);
    if (m_shutdown) {
        LeaveCriticalSection(&m_cs);
        return MF_E_SHUTDOWN;
    }
    m_state = MF_STREAM_STATE_STOPPED;
    if (m_streamActiveReported) {
        m_streamActiveReported = false;
        notifyInactive = true;
    }
    HRESULT hr = m_eventQueue->QueueEventParamVar(MEStreamStopped, GUID_NULL, S_OK, nullptr);
    LeaveCriticalSection(&m_cs);
    if (notifyInactive && m_shm) {
        m_shm->SetStreamActive(false);
    }
    return hr;
}

HRESULT VCamStream::ShutdownStream() {
    bool notifyInactive = false;
    VCamSource* srcToRelease = nullptr;
    EnterCriticalSection(&m_cs);
    m_shutdown = true;
    if (m_streamActiveReported) {
        m_streamActiveReported = false;
        notifyInactive = true;
    }
    if (m_eventQueue) m_eventQueue->Shutdown();
    srcToRelease = m_source;
    m_source = nullptr;
    LeaveCriticalSection(&m_cs);
    if (notifyInactive && m_shm) {
        m_shm->SetStreamActive(false);
    }
    if (srcToRelease) {
        static_cast<IMFMediaSourceEx*>(srcToRelease)->Release();
    }
    return S_OK;
}

IFACEMETHODIMP VCamStream::SetStreamState(MF_STREAM_STATE state) {
    bool reportChange = false;
    bool nextActive = (state == MF_STREAM_STATE_RUNNING);
    EnterCriticalSection(&m_cs);
    if (m_shutdown) {
        LeaveCriticalSection(&m_cs);
        return MF_E_SHUTDOWN;
    }
    m_state = state;
    if (nextActive && !m_streamActiveReported) {
        m_streamActiveReported = true;
        reportChange = true;
    } else if (!nextActive && m_streamActiveReported) {
        m_streamActiveReported = false;
        reportChange = true;
    }
    LeaveCriticalSection(&m_cs);
    if (reportChange && m_shm) {
        m_shm->SetStreamActive(nextActive);
    }
    return S_OK;
}

IFACEMETHODIMP VCamStream::GetStreamState(MF_STREAM_STATE* pState) {
    if (!pState) return E_POINTER;
    EnterCriticalSection(&m_cs);
    *pState = m_state;
    LeaveCriticalSection(&m_cs);
    return S_OK;
}

IFACEMETHODIMP VCamStream::RequestSample(IUnknown* pToken) {
    EnterCriticalSection(&m_cs);
    if (m_shutdown) {
        LeaveCriticalSection(&m_cs);
        return MF_E_SHUTDOWN;
    }
    if (m_state != MF_STREAM_STATE_RUNNING) {
        LeaveCriticalSection(&m_cs);
        return MF_E_INVALIDREQUEST;
    }

    // Pace to ~30fps (33ms) so FrameServer does not spin 100% CPU on placeholder
    ULONGLONG now = GetTickCount64();
    if (m_lastSampleTick != 0 && now >= m_lastSampleTick && (now - m_lastSampleTick) < 30ULL) {
        DWORD waitMs = (DWORD)(30ULL - (now - m_lastSampleTick));
        LeaveCriticalSection(&m_cs);
        Sleep(waitMs);
        EnterCriticalSection(&m_cs);
        if (m_shutdown || m_state != MF_STREAM_STATE_RUNNING) {
            LeaveCriticalSection(&m_cs);
            return MF_E_SHUTDOWN;
        }
    }
    m_lastSampleTick = GetTickCount64();

    HRESULT hr = CreateSampleAndSend(pToken);
    LeaveCriticalSection(&m_cs);
    return hr;
}

HRESULT VCamStream::CreateSampleAndSend(IUnknown* pToken) {
    IMFSample* pSample = nullptr;
    IMFMediaBuffer* pBuffer = nullptr;
    HRESULT hr = MFCreateSample(&pSample);
    if (FAILED(hr)) return hr;

    hr = MFCreateMemoryBuffer(AC_VCAM_NV12_BYTES, &pBuffer);
    if (FAILED(hr)) {
        pSample->Release();
        return hr;
    }

    BYTE* dst = nullptr;
    hr = pBuffer->Lock(&dst, nullptr, nullptr);
    if (SUCCEEDED(hr) && dst) {
        if (m_shm && m_shm->TryCopyLiveRgbFrame(m_scratchRgb)) {
            ConvertRgb24ToNv12(m_scratchRgb.data(), dst, (int)AC_VCAM_WIDTH, (int)AC_VCAM_HEIGHT);
        } else {
            memcpy(dst, m_placeholderNv12.data(), AC_VCAM_NV12_BYTES);
        }
        pBuffer->Unlock();
        pBuffer->SetCurrentLength(AC_VCAM_NV12_BYTES);
    }

    pSample->AddBuffer(pBuffer);
    pBuffer->Release();

    LONGLONG ts = MFGetSystemTime();
    pSample->SetSampleTime(ts);
    pSample->SetSampleDuration(333333LL); // 30 fps

    if (pToken) {
        pSample->SetUnknown(MFSampleExtension_Token, pToken);
    }

    PROPVARIANT var;
    PropVariantInit(&var);
    var.vt = VT_UNKNOWN;
    var.punkVal = pSample;
    pSample->AddRef();

    hr = m_eventQueue->QueueEventParamVar(MEMediaSample, GUID_NULL, S_OK, &var);
    PropVariantClear(&var);
    pSample->Release();
    return hr;
}

// ============================================================
// VCamSource Implementation
// ============================================================
VCamSource::VCamSource() {
    DllAddRef();
    InitializeCriticalSection(&m_cs);
}

VCamSource::~VCamSource() {
    if (m_stream) m_stream->Release();
    if (m_pd) m_pd->Release();
    if (m_streamAttrs) m_streamAttrs->Release();
    if (m_attrs) m_attrs->Release();
    if (m_eventQueue) m_eventQueue->Release();
    m_shm.Close();
    DeleteCriticalSection(&m_cs);
    DllRelease();
}

HRESULT VCamSource::Initialize() {
    HRESULT hr = MFCreateAttributes(&m_attrs, 6);
    if (FAILED(hr)) return hr;

    m_attrs->SetString(MF_DEVSOURCE_ATTRIBUTE_FRIENDLY_NAME, L"All Connect Phone Camera");
    m_attrs->SetGUID(MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE, MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_GUID);
    m_attrs->SetGUID(MF_DEVSOURCE_ATTRIBUTE_SOURCE_TYPE_VIDCAP_CATEGORY, KSCATEGORY_VIDEO_CAMERA);

    hr = MFCreateAttributes(&m_streamAttrs, 4);
    if (FAILED(hr)) return hr;
    m_streamAttrs->SetGUID(MF_DEVICESTREAM_STREAM_CATEGORY, PINNAME_VIDEO_CAPTURE);
    m_streamAttrs->SetUINT32(MF_DEVICESTREAM_STREAM_ID, 0);
    m_streamAttrs->SetUINT32(MF_DEVICESTREAM_FRAMESERVER_SHARED, 1);

    hr = MFCreateEventQueue(&m_eventQueue);
    if (FAILED(hr)) return hr;

    IMFMediaType* pType = nullptr;
    hr = MFCreateMediaType(&pType);
    if (FAILED(hr)) return hr;

    pType->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video);
    pType->SetGUID(MF_MT_SUBTYPE, MFVideoFormat_NV12);
    MFSetAttributeSize(pType, MF_MT_FRAME_SIZE, AC_VCAM_WIDTH, AC_VCAM_HEIGHT);
    MFSetAttributeRatio(pType, MF_MT_FRAME_RATE, AC_VCAM_FPS, 1);
    MFSetAttributeRatio(pType, MF_MT_PIXEL_ASPECT_RATIO, 1, 1);
    pType->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive);
    pType->SetUINT32(MF_MT_DEFAULT_STRIDE, AC_VCAM_WIDTH);
    pType->SetUINT32(MF_MT_ALL_SAMPLES_INDEPENDENT, TRUE);
    pType->SetUINT32(MF_MT_FIXED_SIZE_SAMPLES, TRUE);
    pType->SetUINT32(MF_MT_SAMPLE_SIZE, AC_VCAM_NV12_BYTES);

    IMFStreamDescriptor* pSd = nullptr;
    hr = MFCreateStreamDescriptor(0, 1, &pType, &pSd);
    if (SUCCEEDED(hr)) {
        IMFMediaTypeHandler* pHandler = nullptr;
        if (SUCCEEDED(pSd->GetMediaTypeHandler(&pHandler))) {
            pHandler->SetCurrentMediaType(pType);
            pHandler->Release();
        }
        pSd->SetGUID(MF_DEVICESTREAM_STREAM_CATEGORY, PINNAME_VIDEO_CAPTURE);
        pSd->SetUINT32(MF_DEVICESTREAM_STREAM_ID, 0);
        pSd->SetUINT32(MF_DEVICESTREAM_FRAMESERVER_SHARED, 1);

        hr = MFCreatePresentationDescriptor(1, &pSd, &m_pd);
        if (SUCCEEDED(hr) && m_pd) {
            m_pd->SelectStream(0);
        }
        m_stream = new (std::nothrow) VCamStream(this, pSd, &m_shm);
        pSd->Release();
    }
    pType->Release();

    m_shm.EnsureOpen();
    return (m_pd && m_stream) ? hr : E_OUTOFMEMORY;
}

IFACEMETHODIMP VCamSource::QueryInterface(REFIID riid, void** ppv) {
    if (!ppv) return E_POINTER;
    if (riid == IID_IUnknown || riid == IID_IMFMediaEventGenerator ||
        riid == IID_IMFMediaSource || riid == IID_IMFMediaSourceEx) {
        *ppv = static_cast<IMFMediaSourceEx*>(this);
        AddRef();
        return S_OK;
    }
    if (riid == IID_IMFActivate || riid == IID_IMFAttributes) {
        *ppv = static_cast<IMFActivate*>(this);
        AddRef();
        return S_OK;
    }
    if (riid == IID_IMFGetService) {
        *ppv = static_cast<IMFGetService*>(this);
        AddRef();
        return S_OK;
    }
    if (riid == __uuidof(IKsControl)) {
        *ppv = static_cast<IKsControl*>(this);
        AddRef();
        return S_OK;
    }
    *ppv = nullptr;
    return E_NOINTERFACE;
}

IFACEMETHODIMP_(ULONG) VCamSource::AddRef() {
    return (ULONG)InterlockedIncrement(&m_cRef);
}

IFACEMETHODIMP_(ULONG) VCamSource::Release() {
    ULONG count = (ULONG)InterlockedDecrement(&m_cRef);
    if (count == 0) delete this;
    return count;
}

IFACEMETHODIMP VCamSource::ActivateObject(REFIID riid, void** ppv) {
    return QueryInterface(riid, ppv);
}

IFACEMETHODIMP VCamSource::ShutdownObject() {
    return Shutdown();
}

IFACEMETHODIMP VCamSource::DetachObject() {
    return S_OK;
}

IFACEMETHODIMP VCamSource::GetEvent(DWORD dwFlags, IMFMediaEvent** ppEvent) {
    EnterCriticalSection(&m_cs);
    HRESULT hr = m_shutdown ? MF_E_SHUTDOWN : m_eventQueue->GetEvent(dwFlags, ppEvent);
    LeaveCriticalSection(&m_cs);
    return hr;
}

IFACEMETHODIMP VCamSource::BeginGetEvent(IMFAsyncCallback* pCallback, IUnknown* punkState) {
    EnterCriticalSection(&m_cs);
    HRESULT hr = m_shutdown ? MF_E_SHUTDOWN : m_eventQueue->BeginGetEvent(pCallback, punkState);
    LeaveCriticalSection(&m_cs);
    return hr;
}

IFACEMETHODIMP VCamSource::EndGetEvent(IMFAsyncResult* pResult, IMFMediaEvent** ppEvent) {
    EnterCriticalSection(&m_cs);
    HRESULT hr = m_shutdown ? MF_E_SHUTDOWN : m_eventQueue->EndGetEvent(pResult, ppEvent);
    LeaveCriticalSection(&m_cs);
    return hr;
}

IFACEMETHODIMP VCamSource::QueueEvent(MediaEventType met, REFGUID guidExtendedType, HRESULT hrStatus, const PROPVARIANT* pvValue) {
    EnterCriticalSection(&m_cs);
    HRESULT hr = m_shutdown ? MF_E_SHUTDOWN : m_eventQueue->QueueEventParamVar(met, guidExtendedType, hrStatus, pvValue);
    LeaveCriticalSection(&m_cs);
    return hr;
}

IFACEMETHODIMP VCamSource::GetCharacteristics(DWORD* pdwCharacteristics) {
    if (!pdwCharacteristics) return E_POINTER;
    *pdwCharacteristics = MFMEDIASOURCE_IS_LIVE;
    return S_OK;
}

IFACEMETHODIMP VCamSource::CreatePresentationDescriptor(IMFPresentationDescriptor** ppPresentationDescriptor) {
    if (!ppPresentationDescriptor) return E_POINTER;
    EnterCriticalSection(&m_cs);
    if (m_shutdown || !m_pd) {
        LeaveCriticalSection(&m_cs);
        return MF_E_SHUTDOWN;
    }
    HRESULT hr = m_pd->Clone(ppPresentationDescriptor);
    LeaveCriticalSection(&m_cs);
    return hr;
}

IFACEMETHODIMP VCamSource::Start(IMFPresentationDescriptor* pPresentationDescriptor, const GUID* pguidTimeFormat, const PROPVARIANT* pvarStartPosition) {
    EnterCriticalSection(&m_cs);
    if (m_shutdown || !m_stream) {
        LeaveCriticalSection(&m_cs);
        return MF_E_SHUTDOWN;
    }

    m_shm.SetStreamActive(true);

    IMFStreamDescriptor* pSd = nullptr;
    BOOL fSelected = FALSE;
    if (pPresentationDescriptor && SUCCEEDED(pPresentationDescriptor->GetStreamDescriptorByIndex(0, &fSelected, &pSd))) {
        pSd->Release();
    }

    PROPVARIANT varStream;
    PropVariantInit(&varStream);
    varStream.vt = VT_UNKNOWN;
    varStream.punkVal = static_cast<IMFMediaStream*>(m_stream);
    m_stream->AddRef();

    HRESULT hr = m_eventQueue->QueueEventParamVar(MENewStream, GUID_NULL, S_OK, &varStream);
    PropVariantClear(&varStream);

    if (SUCCEEDED(hr)) {
        hr = m_stream->StartStream(pvarStartPosition);
    }
    if (SUCCEEDED(hr)) {
        hr = m_eventQueue->QueueEventParamVar(MESourceStarted, GUID_NULL, S_OK, pvarStartPosition);
    }
    LeaveCriticalSection(&m_cs);
    return hr;
}

IFACEMETHODIMP VCamSource::Stop() {
    EnterCriticalSection(&m_cs);
    if (m_shutdown) {
        LeaveCriticalSection(&m_cs);
        return MF_E_SHUTDOWN;
    }
    m_shm.SetStreamActive(false);
    if (m_stream) m_stream->StopStream();
    HRESULT hr = m_eventQueue->QueueEventParamVar(MESourceStopped, GUID_NULL, S_OK, nullptr);
    LeaveCriticalSection(&m_cs);
    return hr;
}

IFACEMETHODIMP VCamSource::Pause() {
    return MF_E_INVALID_STATE_TRANSITION;
}

IFACEMETHODIMP VCamSource::Shutdown() {
    EnterCriticalSection(&m_cs);
    m_shutdown = true;
    m_shm.SetStreamActive(false);
    VCamStream* streamToShutdown = nullptr;
    if (m_stream) {
        streamToShutdown = m_stream;
        streamToShutdown->AddRef();
    }
    if (m_eventQueue) m_eventQueue->Shutdown();
    LeaveCriticalSection(&m_cs);
    if (streamToShutdown) {
        streamToShutdown->ShutdownStream();
        streamToShutdown->Release();
    }
    return S_OK;
}

IFACEMETHODIMP VCamSource::GetSourceAttributes(IMFAttributes** ppAttributes) {
    if (!ppAttributes) return E_POINTER;
    *ppAttributes = m_attrs;
    if (m_attrs) m_attrs->AddRef();
    return S_OK;
}

IFACEMETHODIMP VCamSource::GetStreamAttributes(DWORD dwStreamIdentifier, IMFAttributes** ppAttributes) {
    if (!ppAttributes) return E_POINTER;
    if (dwStreamIdentifier != 0) return MF_E_INVALIDSTREAMNUMBER;
    *ppAttributes = m_streamAttrs;
    if (m_streamAttrs) m_streamAttrs->AddRef();
    return S_OK;
}

IFACEMETHODIMP VCamSource::SetD3DManager(IUnknown* pManager) {
    return S_OK;
}

IFACEMETHODIMP VCamSource::GetService(REFGUID guidService, REFIID riid, LPVOID* ppvObject) {
    if (!ppvObject) return E_POINTER;
    *ppvObject = nullptr;
    if (guidService == MF_MEDIASOURCE_SERVICE) {
        return QueryInterface(riid, ppvObject);
    }
    return MF_E_UNSUPPORTED_SERVICE;
}

IFACEMETHODIMP VCamSource::KsProperty(PKSPROPERTY Property, ULONG PropertyLength, LPVOID PropertyData, ULONG DataLength, ULONG* BytesReturned) {
    if (BytesReturned) *BytesReturned = 0;
    return HRESULT_FROM_WIN32(ERROR_SET_NOT_FOUND);
}

IFACEMETHODIMP VCamSource::KsMethod(PKSMETHOD Method, ULONG MethodLength, LPVOID MethodData, ULONG DataLength, ULONG* BytesReturned) {
    if (BytesReturned) *BytesReturned = 0;
    return HRESULT_FROM_WIN32(ERROR_SET_NOT_FOUND);
}

IFACEMETHODIMP VCamSource::KsEvent(PKSEVENT Event, ULONG EventLength, LPVOID EventData, ULONG DataLength, ULONG* BytesReturned) {
    if (BytesReturned) *BytesReturned = 0;
    return HRESULT_FROM_WIN32(ERROR_SET_NOT_FOUND);
}

// ============================================================
// IClassFactory & COM DLL Exports
// ============================================================
class VCamFactory : public IClassFactory {
public:
    VCamFactory() { DllAddRef(); }
    ~VCamFactory() { DllRelease(); }

    IFACEMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == IID_IUnknown || riid == IID_IClassFactory) {
            *ppv = static_cast<IClassFactory*>(this);
            AddRef();
            return S_OK;
        }
        *ppv = nullptr;
        return E_NOINTERFACE;
    }

    IFACEMETHODIMP_(ULONG) AddRef() override { return (ULONG)InterlockedIncrement(&m_cRef); }
    IFACEMETHODIMP_(ULONG) Release() override {
        ULONG c = (ULONG)InterlockedDecrement(&m_cRef);
        if (c == 0) delete this;
        return c;
    }

    IFACEMETHODIMP CreateInstance(IUnknown* pUnkOuter, REFIID riid, void** ppv) override {
        if (pUnkOuter != nullptr) return CLASS_E_NOAGGREGATION;
        VCamSource* src = new (std::nothrow) VCamSource();
        if (!src) return E_OUTOFMEMORY;
        HRESULT hr = src->Initialize();
        if (SUCCEEDED(hr)) {
            hr = src->QueryInterface(riid, ppv);
        }
        src->Release();
        return hr;
    }

    IFACEMETHODIMP LockServer(BOOL fLock) override {
        if (fLock) DllAddRef();
        else DllRelease();
        return S_OK;
    }

private:
    volatile LONG m_cRef = 1;
};

BOOL APIENTRY DllMain(HMODULE hModule, DWORD ul_reason_for_call, LPVOID lpReserved) {
    if (ul_reason_for_call == DLL_PROCESS_ATTACH) {
        g_hModule = hModule;
        DisableThreadLibraryCalls(hModule);
    }
    return TRUE;
}

STDAPI DllCanUnloadNow() {
    return (g_cRefModule == 0) ? S_OK : S_FALSE;
}

STDAPI DllGetClassObject(REFCLSID rclsid, REFIID riid, LPVOID* ppv) {
    if (!ppv) return E_POINTER;
    *ppv = nullptr;
    if (!IsEqualCLSID(rclsid, CLSID_AllConnectVCam)) {
        return CLASS_E_CLASSNOTAVAILABLE;
    }
    VCamFactory* factory = new (std::nothrow) VCamFactory();
    if (!factory) return E_OUTOFMEMORY;
    HRESULT hr = factory->QueryInterface(riid, ppv);
    factory->Release();
    return hr;
}

STDAPI DllRegisterServer() {
    wchar_t modulePath[MAX_PATH] = {};
    if (!GetModuleFileNameW(g_hModule, modulePath, MAX_PATH)) {
        return HRESULT_FROM_WIN32(GetLastError());
    }

    const wchar_t* subkey = L"CLSID\\{A11C0001-7D2B-4E91-9A4C-AC0000000001}";
    const wchar_t* inproc = L"CLSID\\{A11C0001-7D2B-4E91-9A4C-AC0000000001}\\InprocServer32";

    HKEY hKey = nullptr;
    LONG err = RegCreateKeyExW(HKEY_CLASSES_ROOT, subkey, 0, nullptr, 0, KEY_WRITE, nullptr, &hKey, nullptr);
    if (err != ERROR_SUCCESS) return HRESULT_FROM_WIN32(err);
    const wchar_t* desc = L"All Connect Virtual Camera Source";
    RegSetValueExW(hKey, nullptr, 0, REG_SZ, (const BYTE*)desc, (DWORD)((wcslen(desc) + 1) * sizeof(wchar_t)));
    RegCloseKey(hKey);

    err = RegCreateKeyExW(HKEY_CLASSES_ROOT, inproc, 0, nullptr, 0, KEY_WRITE, nullptr, &hKey, nullptr);
    if (err != ERROR_SUCCESS) return HRESULT_FROM_WIN32(err);
    RegSetValueExW(hKey, nullptr, 0, REG_SZ, (const BYTE*)modulePath, (DWORD)((wcslen(modulePath) + 1) * sizeof(wchar_t)));
    const wchar_t* model = L"Both";
    RegSetValueExW(hKey, L"ThreadingModel", 0, REG_SZ, (const BYTE*)model, (DWORD)((wcslen(model) + 1) * sizeof(wchar_t)));
    RegCloseKey(hKey);

    return S_OK;
}

STDAPI DllUnregisterServer() {
    RegDeleteTreeW(HKEY_CLASSES_ROOT, L"CLSID\\{A11C0001-7D2B-4E91-9A4C-AC0000000001}");
    return S_OK;
}
