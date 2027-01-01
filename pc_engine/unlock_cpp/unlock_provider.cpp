#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <unknwn.h>
#include <credentialprovider.h>
#include <ntsecapi.h>
#include <sddl.h>
#include <shlwapi.h>
#include <aclapi.h>
#include <initguid.h>
#include <new>
#include <string>
#include <vector>

#include "shared_unlock.h"

#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "shlwapi.lib")
#pragma comment(lib, "advapi32.lib")
#pragma comment(lib, "secur32.lib")
#pragma comment(lib, "user32.lib")

static HMODULE g_hModule = nullptr;
static volatile LONG g_cRefModule = 0;

static void DllAddRef() { InterlockedIncrement(&g_cRefModule); }
static void DllRelease() { InterlockedDecrement(&g_cRefModule); }

static HRESULT DupStringCoTask(const wchar_t* src, LPWSTR* ppDst) {
    if (!ppDst) return E_POINTER;
    *ppDst = nullptr;
    if (!src) return SHStrDupW(L"", ppDst);
    return SHStrDupW(src, ppDst);
}

static bool VerifyPipeServerIsSystem(HANDLE hPipe) {
    ULONG serverPid = 0;
    if (!GetNamedPipeServerProcessId(hPipe, &serverPid) || serverPid == 0) {
        return false;
    }
    HANDLE hProc = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, serverPid);
    if (!hProc) {
        return false;
    }
    HANDLE hToken = nullptr;
    bool isSystem = false;
    if (OpenProcessToken(hProc, TOKEN_QUERY, &hToken)) {
        DWORD needed = 0;
        GetTokenInformation(hToken, TokenUser, nullptr, 0, &needed);
        if (needed > 0) {
            std::vector<BYTE> buf(needed);
            if (GetTokenInformation(hToken, TokenUser, buf.data(), needed, &needed)) {
                PTOKEN_USER pUser = reinterpret_cast<PTOKEN_USER>(buf.data());
                if (pUser->User.Sid && IsWellKnownSid(pUser->User.Sid, WinLocalSystemSid)) {
                    isSystem = true;
                }
            }
        }
        CloseHandle(hToken);
    }
    CloseHandle(hProc);
    return isSystem;
}

static void WipeWString(std::wstring& s) {
    if (!s.empty()) {
        SecureZeroMemory(&s[0], s.size() * sizeof(wchar_t));
        s.clear();
    }
}

static bool ReadExact(HANDLE hPipe, void* dst, DWORD totalBytes) {
    BYTE* out = static_cast<BYTE*>(dst);
    DWORD totalRead = 0;
    while (totalRead < totalBytes) {
        DWORD chunk = 0;
        if (!ReadFile(hPipe, out + totalRead, totalBytes - totalRead, &chunk, nullptr) || chunk == 0) {
            return false;
        }
        totalRead += chunk;
    }
    return true;
}

enum FIELD_IDS {
    FID_TILE_IMAGE = 0,
    FID_LARGE_TEXT = 1,
    FID_SMALL_TEXT = 2,
    FID_SUBMIT_BTN = 3,
    FID_NUM_FIELDS = 4
};

static const CREDENTIAL_PROVIDER_FIELD_DESCRIPTOR s_fieldDescs[FID_NUM_FIELDS] = {
    { FID_TILE_IMAGE, CPFT_TILE_IMAGE, L"All Connect", GUID_NULL },
    { FID_LARGE_TEXT, CPFT_LARGE_TEXT, L"All Connect Biometric Unlock", GUID_NULL },
    { FID_SMALL_TEXT, CPFT_SMALL_TEXT, L"Status", GUID_NULL },
    { FID_SUBMIT_BTN, CPFT_SUBMIT_BUTTON, L"Unlock", GUID_NULL },
};

// ============================================================
// Credential Tile V2
// ============================================================
class AllConnectCredential : public ICredentialProviderCredential2 {
public:
    AllConnectCredential() {
        DllAddRef();
        InitializeCriticalSection(&m_cs);
    }

    ~AllConnectCredential() {
        ClearCredentials();
        if (m_pEvents) m_pEvents->Release();
        DeleteCriticalSection(&m_cs);
        DllRelease();
    }

    void Initialize(
        CREDENTIAL_PROVIDER_USAGE_SCENARIO cpus,
        const std::wstring& userSid,
        const std::wstring& domain,
        const std::wstring& username,
        const std::wstring& password,
        bool hasUnlock
    ) {
        EnterCriticalSection(&m_cs);
        m_cpus = cpus;
        m_userSid = userSid;
        m_domain = domain;
        m_username = username;
        m_password = password;
        m_hasPendingUnlock = hasUnlock;
        LeaveCriticalSection(&m_cs);
    }

    void ClearCredentials() {
        EnterCriticalSection(&m_cs);
        WipeWString(m_domain);
        WipeWString(m_username);
        WipeWString(m_password);
        m_hasPendingUnlock = false;
        LeaveCriticalSection(&m_cs);
    }

    void SetClearPendingCallback(void (*cb)(void*), void* ctx) {
        EnterCriticalSection(&m_cs);
        m_onClearPending = cb;
        m_onClearPendingCtx = ctx;
        LeaveCriticalSection(&m_cs);
    }

    // IUnknown
    IFACEMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == IID_IUnknown || riid == IID_ICredentialProviderCredential ||
            riid == IID_ICredentialProviderCredential2) {
            *ppv = static_cast<ICredentialProviderCredential2*>(this);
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

    // ICredentialProviderCredential
    IFACEMETHODIMP Advise(ICredentialProviderCredentialEvents* pcpce) override {
        EnterCriticalSection(&m_cs);
        if (m_pEvents) m_pEvents->Release();
        m_pEvents = pcpce;
        if (m_pEvents) m_pEvents->AddRef();
        LeaveCriticalSection(&m_cs);
        return S_OK;
    }

    IFACEMETHODIMP UnAdvise() override {
        EnterCriticalSection(&m_cs);
        if (m_pEvents) {
            m_pEvents->Release();
            m_pEvents = nullptr;
        }
        LeaveCriticalSection(&m_cs);
        return S_OK;
    }

    IFACEMETHODIMP SetSelected(BOOL* pbAutoLogon) override {
        if (!pbAutoLogon) return E_POINTER;
        EnterCriticalSection(&m_cs);
        *pbAutoLogon = m_hasPendingUnlock ? TRUE : FALSE;
        LeaveCriticalSection(&m_cs);
        return S_OK;
    }

    IFACEMETHODIMP SetDeselected() override { return S_OK; }

    IFACEMETHODIMP GetFieldState(
        DWORD dwFieldID,
        CREDENTIAL_PROVIDER_FIELD_STATE* pcpfs,
        CREDENTIAL_PROVIDER_FIELD_INTERACTIVE_STATE* pcpfis
    ) override {
        if (!pcpfs || !pcpfis) return E_POINTER;
        *pcpfis = CPFIS_NONE;
        switch (dwFieldID) {
            case FID_TILE_IMAGE:
            case FID_LARGE_TEXT:
            case FID_SMALL_TEXT:
                *pcpfs = CPFS_DISPLAY_IN_BOTH;
                return S_OK;
            case FID_SUBMIT_BTN:
                *pcpfs = CPFS_HIDDEN;
                return S_OK;
            default:
                return E_INVALIDARG;
        }
    }

    IFACEMETHODIMP GetStringValue(DWORD dwFieldID, LPWSTR* ppsz) override {
        if (!ppsz) return E_POINTER;
        *ppsz = nullptr;
        EnterCriticalSection(&m_cs);
        HRESULT hr = E_INVALIDARG;
        switch (dwFieldID) {
            case FID_LARGE_TEXT:
                hr = DupStringCoTask(L"All Connect Biometric Unlock", ppsz);
                break;
            case FID_SMALL_TEXT:
                hr = DupStringCoTask(
                    m_hasPendingUnlock
                        ? L"Phone fingerprint verified — unlocking..."
                        : L"Tap 'Unlock Laptop' in All Connect on your phone",
                    ppsz
                );
                break;
            default:
                break;
        }
        LeaveCriticalSection(&m_cs);
        return hr;
    }

    IFACEMETHODIMP GetBitmapValue(DWORD dwFieldID, HBITMAP* phbmp) override {
        if (!phbmp) return E_POINTER;
        *phbmp = nullptr;
        if (dwFieldID != FID_TILE_IMAGE) return E_INVALIDARG;
        // Clean minimal dark teal tile badge via GDI so no missing resource failures
        HDC screenDc = GetDC(nullptr);
        HDC memDc = CreateCompatibleDC(screenDc);
        BITMAPINFO bmi = {};
        bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
        bmi.bmiHeader.biWidth = 128;
        bmi.bmiHeader.biHeight = 128;
        bmi.bmiHeader.biPlanes = 1;
        bmi.bmiHeader.biBitCount = 32;
        bmi.bmiHeader.biCompression = BI_RGB;
        void* bits = nullptr;
        HBITMAP hBmp = CreateDIBSection(memDc, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
        if (hBmp) {
            HGDIOBJ old = SelectObject(memDc, hBmp);
            RECT rc = { 0, 0, 128, 128 };
            HBRUSH bg = CreateSolidBrush(RGB(19, 27, 46));
            FillRect(memDc, &rc, bg);
            DeleteObject(bg);
            HPEN pen = CreatePen(PS_SOLID, 4, RGB(0, 210, 184));
            HGDIOBJ oldPen = SelectObject(memDc, pen);
            HGDIOBJ oldBr = SelectObject(memDc, GetStockObject(NULL_BRUSH));
            Ellipse(memDc, 24, 24, 104, 104);
            SelectObject(memDc, oldBr);
            SelectObject(memDc, oldPen);
            DeleteObject(pen);
            SelectObject(memDc, old);
            if (bits) {
                uint32_t* px = static_cast<uint32_t*>(bits);
                for (int i = 0; i < 128 * 128; ++i) {
                    px[i] |= 0xFF000000u;
                }
            }
        }
        DeleteDC(memDc);
        if (screenDc) ReleaseDC(nullptr, screenDc);
        *phbmp = hBmp;
        return hBmp ? S_OK : E_OUTOFMEMORY;
    }

    IFACEMETHODIMP GetCheckboxValue(DWORD, BOOL*, LPWSTR*) override { return E_NOTIMPL; }
    IFACEMETHODIMP GetSubmitButtonValue(DWORD dwFieldID, DWORD* pdwAdjacentTo) override {
        if (!pdwAdjacentTo) return E_POINTER;
        if (dwFieldID == FID_SUBMIT_BTN) {
            *pdwAdjacentTo = FID_SMALL_TEXT;
            return S_OK;
        }
        return E_INVALIDARG;
    }
    IFACEMETHODIMP GetComboBoxValueCount(DWORD, DWORD*, DWORD*) override { return E_NOTIMPL; }
    IFACEMETHODIMP GetComboBoxValueAt(DWORD, DWORD, LPWSTR*) override { return E_NOTIMPL; }
    IFACEMETHODIMP SetStringValue(DWORD, LPCWSTR) override { return E_NOTIMPL; }
    IFACEMETHODIMP SetCheckboxValue(DWORD, BOOL) override { return E_NOTIMPL; }
    IFACEMETHODIMP SetComboBoxSelectedValue(DWORD, DWORD) override { return E_NOTIMPL; }
    IFACEMETHODIMP CommandLinkClicked(DWORD) override { return E_NOTIMPL; }

    IFACEMETHODIMP GetSerialization(
        CREDENTIAL_PROVIDER_GET_SERIALIZATION_RESPONSE* pcpgsr,
        CREDENTIAL_PROVIDER_CREDENTIAL_SERIALIZATION* pcpcs,
        LPWSTR* ppszOptionalStatusText,
        CREDENTIAL_PROVIDER_STATUS_ICON* pcpsiOptionalStatusIcon
    ) override {
        if (!pcpgsr || !pcpcs) return E_POINTER;
        ZeroMemory(pcpcs, sizeof(*pcpcs));
        if (ppszOptionalStatusText) *ppszOptionalStatusText = nullptr;
        if (pcpsiOptionalStatusIcon) *pcpsiOptionalStatusIcon = CPSI_NONE;

        EnterCriticalSection(&m_cs);
        if (!m_hasPendingUnlock || m_username.empty() || m_password.empty()) {
            LeaveCriticalSection(&m_cs);
            *pcpgsr = CPGSR_NO_CREDENTIAL_NOT_FINISHED;
            return S_OK;
        }

        // Lookup Negotiate authentication package ID (handles Local, Microsoft Account, Domain)
        HANDLE hLsa = nullptr;
        ULONG authPkg = 0;
        NTSTATUS lsaStatus = LsaConnectUntrusted(&hLsa);
        NTSTATUS lookupStatus = -1;
        if (lsaStatus == 0 && hLsa) {
            const char* pkgName = "Negotiate";
            LSA_STRING lsaName = {};
            lsaName.Buffer = const_cast<PCHAR>(pkgName);
            lsaName.Length = (USHORT)strlen(pkgName);
            lsaName.MaximumLength = lsaName.Length;
            lookupStatus = LsaLookupAuthenticationPackage(hLsa, &lsaName, &authPkg);
            LsaDeregisterLogonProcess(hLsa);
        }
        if (lsaStatus != 0 || lookupStatus != 0) {
            LeaveCriticalSection(&m_cs);
            *pcpgsr = CPGSR_NO_CREDENTIAL_NOT_FINISHED;
            return S_OK;
        }

        const size_t domBytes = m_domain.size() * sizeof(wchar_t);
        const size_t userBytes = m_username.size() * sizeof(wchar_t);
        const size_t passBytes = m_password.size() * sizeof(wchar_t);
        const size_t headerSize = sizeof(KERB_INTERACTIVE_UNLOCK_LOGON);
        const size_t totalBytes = headerSize + domBytes + userBytes + passBytes;

        BYTE* raw = (BYTE*)CoTaskMemAlloc(totalBytes);
        if (!raw) {
            ClearCredentials();
            LeaveCriticalSection(&m_cs);
            *pcpgsr = CPGSR_NO_CREDENTIAL_FINISHED;
            return E_OUTOFMEMORY;
        }
        ZeroMemory(raw, totalBytes);

        KERB_INTERACTIVE_UNLOCK_LOGON* pUnlock = reinterpret_cast<KERB_INTERACTIVE_UNLOCK_LOGON*>(raw);
        pUnlock->Logon.MessageType = (m_cpus == CPUS_UNLOCK_WORKSTATION)
            ? KerbWorkstationUnlockLogon
            : KerbInteractiveLogon;

        size_t offset = headerSize;
        if (domBytes > 0) {
            memcpy(raw + offset, m_domain.data(), domBytes);
            pUnlock->Logon.LogonDomainName.Length = (USHORT)domBytes;
            pUnlock->Logon.LogonDomainName.MaximumLength = (USHORT)domBytes;
            pUnlock->Logon.LogonDomainName.Buffer = reinterpret_cast<PWSTR>((ULONG_PTR)offset);
            offset += domBytes;
        }
        if (userBytes > 0) {
            memcpy(raw + offset, m_username.data(), userBytes);
            pUnlock->Logon.UserName.Length = (USHORT)userBytes;
            pUnlock->Logon.UserName.MaximumLength = (USHORT)userBytes;
            pUnlock->Logon.UserName.Buffer = reinterpret_cast<PWSTR>((ULONG_PTR)offset);
            offset += userBytes;
        }
        if (passBytes > 0) {
            memcpy(raw + offset, m_password.data(), passBytes);
            pUnlock->Logon.Password.Length = (USHORT)passBytes;
            pUnlock->Logon.Password.MaximumLength = (USHORT)passBytes;
            pUnlock->Logon.Password.Buffer = reinterpret_cast<PWSTR>((ULONG_PTR)offset);
        }

        pcpcs->ulAuthenticationPackage = authPkg;
        pcpcs->clsidCredentialProvider = CLSID_AllConnectUnlock;
        pcpcs->cbSerialization = (ULONG)totalBytes;
        pcpcs->rgbSerialization = raw;

        // Immediately wipe plaintext credentials from memory after serialization
        WipeWString(m_domain);
        WipeWString(m_username);
        WipeWString(m_password);
        m_hasPendingUnlock = false;
        void (*clearCb)(void*) = m_onClearPending;
        void* clearCtx = m_onClearPendingCtx;

        LeaveCriticalSection(&m_cs);
        if (clearCb) clearCb(clearCtx);
        *pcpgsr = CPGSR_RETURN_CREDENTIAL_FINISHED;
        return S_OK;
    }

    IFACEMETHODIMP ReportResult(
        NTSTATUS ntsStatus,
        NTSTATUS,
        LPWSTR* ppszOptionalStatusText,
        CREDENTIAL_PROVIDER_STATUS_ICON* pcpsiOptionalStatusIcon
    ) override {
        ClearCredentials();
        void (*clearCb)(void*) = nullptr;
        void* clearCtx = nullptr;
        EnterCriticalSection(&m_cs);
        clearCb = m_onClearPending;
        clearCtx = m_onClearPendingCtx;
        LeaveCriticalSection(&m_cs);
        if (clearCb) clearCb(clearCtx);
        if (ppszOptionalStatusText) *ppszOptionalStatusText = nullptr;
        if (pcpsiOptionalStatusIcon) *pcpsiOptionalStatusIcon = CPSI_NONE;
        if (ntsStatus != 0) {
            if (ppszOptionalStatusText) {
                DupStringCoTask(
                    L"Unlock failed — verify Windows password in All Connect Settings",
                    ppszOptionalStatusText
                );
            }
            if (pcpsiOptionalStatusIcon) *pcpsiOptionalStatusIcon = CPSI_ERROR;
        }
        return S_OK;
    }

    // ICredentialProviderCredential2
    IFACEMETHODIMP GetUserSid(LPWSTR* sid) override {
        if (!sid) return E_POINTER;
        *sid = nullptr;
        EnterCriticalSection(&m_cs);
        HRESULT hr = m_userSid.empty() ? E_FAIL : DupStringCoTask(m_userSid.c_str(), sid);
        LeaveCriticalSection(&m_cs);
        return hr;
    }

private:
    volatile LONG m_cRef = 1;
    CRITICAL_SECTION m_cs;
    ICredentialProviderCredentialEvents* m_pEvents = nullptr;
    CREDENTIAL_PROVIDER_USAGE_SCENARIO m_cpus = CPUS_INVALID;
    std::wstring m_userSid;
    std::wstring m_domain;
    std::wstring m_username;
    std::wstring m_password;
    bool m_hasPendingUnlock = false;
    void (*m_onClearPending)(void*) = nullptr;
    void* m_onClearPendingCtx = nullptr;
};

// ============================================================
// Credential Provider V2 Implementation
// ============================================================
class AllConnectProvider : public ICredentialProvider,
                           public ICredentialProviderSetUserArray {
public:
    AllConnectProvider() {
        DllAddRef();
        InitializeCriticalSection(&m_cs);
        m_stopEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
        m_cred = new (std::nothrow) AllConnectCredential();
        if (m_cred) {
            m_cred->SetClearPendingCallback(&AllConnectProvider::OnClearPendingThunk, this);
        }
    }

    ~AllConnectProvider() {
        StopPipeThread();
        if (m_pEvents) m_pEvents->Release();
        if (m_cred) {
            m_cred->SetClearPendingCallback(nullptr, nullptr);
            m_cred->Release();
        }
        if (m_stopEvent) CloseHandle(m_stopEvent);
        WipeWString(m_pendingDom);
        WipeWString(m_pendingUser);
        WipeWString(m_pendingPass);
        DeleteCriticalSection(&m_cs);
        DllRelease();
    }

    void ClearPendingCredentials() {
        EnterCriticalSection(&m_cs);
        WipeWString(m_pendingDom);
        WipeWString(m_pendingUser);
        WipeWString(m_pendingPass);
        m_hasPendingUnlock = false;
        m_pendingTick = 0;
        LeaveCriticalSection(&m_cs);
    }

    static void OnClearPendingThunk(void* ctx) {
        if (ctx) {
            reinterpret_cast<AllConnectProvider*>(ctx)->ClearPendingCredentials();
        }
    }

    // IUnknown
    IFACEMETHODIMP QueryInterface(REFIID riid, void** ppv) override {
        if (!ppv) return E_POINTER;
        if (riid == IID_IUnknown || riid == IID_ICredentialProvider) {
            *ppv = static_cast<ICredentialProvider*>(this);
            AddRef();
            return S_OK;
        }
        if (riid == IID_ICredentialProviderSetUserArray) {
            *ppv = static_cast<ICredentialProviderSetUserArray*>(this);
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

    // ICredentialProviderSetUserArray
    IFACEMETHODIMP SetUserArray(ICredentialProviderUserArray* users) override {
        if (!users) return E_INVALIDARG;
        DWORD count = 0;
        if (FAILED(users->GetCount(&count)) || count == 0) {
            return S_OK;
        }
        EnterCriticalSection(&m_cs);
        m_userSids.clear();
        for (DWORD i = 0; i < count; ++i) {
            ICredentialProviderUser* pUser = nullptr;
            if (SUCCEEDED(users->GetAt(i, &pUser)) && pUser) {
                LPWSTR pszSid = nullptr;
                if (SUCCEEDED(pUser->GetSid(&pszSid)) && pszSid) {
                    m_userSids.emplace_back(pszSid);
                    CoTaskMemFree(pszSid);
                }
                pUser->Release();
            }
        }
        if (!m_userSids.empty() && m_cred) {
            m_cred->Initialize(m_cpus, m_userSids[0], L"", L"", L"", false);
        }
        LeaveCriticalSection(&m_cs);
        return S_OK;
    }

    // ICredentialProvider
    IFACEMETHODIMP SetUsageScenario(CREDENTIAL_PROVIDER_USAGE_SCENARIO cpus, DWORD) override {
        switch (cpus) {
            case CPUS_LOGON:
            case CPUS_UNLOCK_WORKSTATION:
                m_cpus = cpus;
                return S_OK;
            default:
                return E_NOTIMPL;
        }
    }

    IFACEMETHODIMP SetSerialization(const CREDENTIAL_PROVIDER_CREDENTIAL_SERIALIZATION*) override {
        return E_NOTIMPL;
    }

    IFACEMETHODIMP Advise(ICredentialProviderEvents* pcpe, UINT_PTR upAdviseContext) override {
        EnterCriticalSection(&m_cs);
        if (m_pEvents) m_pEvents->Release();
        m_pEvents = pcpe;
        if (m_pEvents) m_pEvents->AddRef();
        m_adviseContext = upAdviseContext;
        LeaveCriticalSection(&m_cs);

        StartPipeThread();
        return S_OK;
    }

    IFACEMETHODIMP UnAdvise() override {
        StopPipeThread();
        EnterCriticalSection(&m_cs);
        if (m_pEvents) {
            m_pEvents->Release();
            m_pEvents = nullptr;
        }
        m_adviseContext = 0;
        LeaveCriticalSection(&m_cs);
        return S_OK;
    }

    IFACEMETHODIMP GetFieldDescriptorCount(DWORD* pdwCount) override {
        if (!pdwCount) return E_POINTER;
        *pdwCount = FID_NUM_FIELDS;
        return S_OK;
    }

    IFACEMETHODIMP GetFieldDescriptorAt(DWORD dwIndex, CREDENTIAL_PROVIDER_FIELD_DESCRIPTOR** ppcpfd) override {
        if (!ppcpfd) return E_POINTER;
        *ppcpfd = nullptr;
        if (dwIndex >= FID_NUM_FIELDS) return E_INVALIDARG;
        CREDENTIAL_PROVIDER_FIELD_DESCRIPTOR* desc =
            (CREDENTIAL_PROVIDER_FIELD_DESCRIPTOR*)CoTaskMemAlloc(sizeof(CREDENTIAL_PROVIDER_FIELD_DESCRIPTOR));
        if (!desc) return E_OUTOFMEMORY;
        desc->dwFieldID = s_fieldDescs[dwIndex].dwFieldID;
        desc->cpft = s_fieldDescs[dwIndex].cpft;
        desc->guidFieldType = s_fieldDescs[dwIndex].guidFieldType;
        if (FAILED(DupStringCoTask(s_fieldDescs[dwIndex].pszLabel, &desc->pszLabel))) {
            CoTaskMemFree(desc);
            return E_OUTOFMEMORY;
        }
        *ppcpfd = desc;
        return S_OK;
    }

    IFACEMETHODIMP GetCredentialCount(
        DWORD* pdwCount,
        DWORD* pdwDefault,
        BOOL* pbAutoLogonWithDefault
    ) override {
        if (!pdwCount || !pdwDefault || !pbAutoLogonWithDefault) return E_POINTER;
        EnterCriticalSection(&m_cs);
        if (m_hasPendingUnlock && (GetTickCount64() - m_pendingTick) > 15000ULL) {
            // Expire unused unlock payload after 15 seconds and wipe memory
            WipeWString(m_pendingDom);
            WipeWString(m_pendingUser);
            WipeWString(m_pendingPass);
            m_hasPendingUnlock = false;
            if (m_cred) m_cred->ClearCredentials();
        }
        *pdwCount = 1;
        if (m_hasPendingUnlock) {
            *pdwDefault = 0;
            *pbAutoLogonWithDefault = TRUE;
        } else {
            *pdwDefault = CREDENTIAL_PROVIDER_NO_DEFAULT;
            *pbAutoLogonWithDefault = FALSE;
        }
        LeaveCriticalSection(&m_cs);
        return S_OK;
    }

    IFACEMETHODIMP GetCredentialAt(DWORD dwIndex, ICredentialProviderCredential** ppcpc) override {
        if (!ppcpc) return E_POINTER;
        *ppcpc = nullptr;
        if (dwIndex != 0 || !m_cred) return E_INVALIDARG;

        EnterCriticalSection(&m_cs);
        std::wstring sid = m_userSids.empty() ? L"" : m_userSids[0];
        if (!m_pendingUser.empty()) {
            // Match Windows user SID to stored username when multiple local users exist
            for (const auto& candidate : m_userSids) {
                PSID pSid = nullptr;
                if (ConvertStringSidToSidW(candidate.c_str(), &pSid) && pSid) {
                    wchar_t nameBuf[256] = {};
                    wchar_t domBuf[256] = {};
                    DWORD nameLen = 256, domLen = 256;
                    SID_NAME_USE use = SidTypeUser;
                    if (LookupAccountSidW(nullptr, pSid, nameBuf, &nameLen, domBuf, &domLen, &use)) {
                        bool matched = (_wcsicmp(nameBuf, m_pendingUser.c_str()) == 0);
                        if (!matched) {
                            size_t atPos = m_pendingUser.find(L'@');
                            if (atPos != std::wstring::npos && atPos > 0) {
                                std::wstring localPart = m_pendingUser.substr(0, atPos);
                                matched = (_wcsicmp(nameBuf, localPart.c_str()) == 0);
                            }
                        }
                        if (matched) {
                            sid = candidate;
                            LocalFree(pSid);
                            break;
                        }
                    }
                    LocalFree(pSid);
                }
            }
        }
        m_cred->Initialize(m_cpus, sid, m_pendingDom, m_pendingUser, m_pendingPass, m_hasPendingUnlock);
        LeaveCriticalSection(&m_cs);

        return m_cred->QueryInterface(IID_ICredentialProviderCredential, reinterpret_cast<void**>(ppcpc));
    }

private:
    void StartPipeThread() {
        if (m_thread) return;
        ResetEvent(m_stopEvent);
        m_thread = CreateThread(nullptr, 0, PipeThreadProc, this, 0, nullptr);
    }

    void StopPipeThread() {
        if (m_stopEvent) SetEvent(m_stopEvent);
        if (m_thread) {
            WaitForSingleObject(m_thread, 2000);
            CloseHandle(m_thread);
            m_thread = nullptr;
        }
    }

    static DWORD WINAPI PipeThreadProc(LPVOID param) {
        AllConnectProvider* self = reinterpret_cast<AllConnectProvider*>(param);
        self->PipeLoop();
        return 0;
    }

    void PipeLoop() {
        while (WaitForSingleObject(m_stopEvent, 250) == WAIT_TIMEOUT) {
            HANDLE hPipe = CreateFileW(
                AC_UNLOCK_PIPE_NAME,
                GENERIC_READ,
                0,
                nullptr,
                OPEN_EXISTING,
                0,
                nullptr
            );
            if (hPipe == INVALID_HANDLE_VALUE) {
                continue;
            }

            if (!VerifyPipeServerIsSystem(hPipe)) {
                CloseHandle(hPipe);
                continue;
            }

            AC_UNLOCK_PIPE_HEADER hdr = {};
            if (ReadExact(hPipe, &hdr, sizeof(hdr)) &&
                hdr.magic == AC_UNLOCK_PIPE_MAGIC &&
                hdr.version == AC_UNLOCK_PIPE_VER &&
                hdr.domain_chars <= 512 &&
                hdr.username_chars > 0 && hdr.username_chars <= 512 &&
                hdr.password_chars > 0 && hdr.password_chars <= 512) {

                const size_t totalChars =
                    (size_t)hdr.domain_chars + hdr.username_chars + hdr.password_chars;
                const size_t payloadBytes = totalChars * sizeof(wchar_t);
                std::vector<wchar_t> buf(totalChars, 0);
                if (ReadExact(hPipe, buf.data(), (DWORD)payloadBytes)) {

                    size_t pos = 0;
                    std::wstring dom(buf.data() + pos, hdr.domain_chars);
                    pos += hdr.domain_chars;
                    std::wstring usr(buf.data() + pos, hdr.username_chars);
                    pos += hdr.username_chars;
                    std::wstring pwd(buf.data() + pos, hdr.password_chars);

                    SecureZeroMemory(buf.data(), payloadBytes);

                    ICredentialProviderEvents* pEvents = nullptr;
                    UINT_PTR ctx = 0;
                    EnterCriticalSection(&m_cs);
                    m_pendingDom = std::move(dom);
                    m_pendingUser = std::move(usr);
                    m_pendingPass = std::move(pwd);
                    m_hasPendingUnlock = true;
                    m_pendingTick = GetTickCount64();
                    pEvents = m_pEvents;
                    if (pEvents) pEvents->AddRef();
                    ctx = m_adviseContext;
                    LeaveCriticalSection(&m_cs);

                    WipeWString(dom);
                    WipeWString(usr);
                    WipeWString(pwd);

                    if (pEvents) {
                        pEvents->CredentialsChanged(ctx);
                        pEvents->Release();
                    }
                } else {
                    SecureZeroMemory(buf.data(), payloadBytes);
                }
            }
            CloseHandle(hPipe);
        }
    }

    volatile LONG m_cRef = 1;
    CRITICAL_SECTION m_cs;
    ICredentialProviderEvents* m_pEvents = nullptr;
    UINT_PTR m_adviseContext = 0;
    CREDENTIAL_PROVIDER_USAGE_SCENARIO m_cpus = CPUS_INVALID;
    AllConnectCredential* m_cred = nullptr;
    std::vector<std::wstring> m_userSids;

    HANDLE m_stopEvent = nullptr;
    HANDLE m_thread = nullptr;

    std::wstring m_pendingDom;
    std::wstring m_pendingUser;
    std::wstring m_pendingPass;
    bool m_hasPendingUnlock = false;
    ULONGLONG m_pendingTick = 0;
};

// ============================================================
// IClassFactory & COM Registration
// ============================================================
class UnlockClassFactory : public IClassFactory {
public:
    UnlockClassFactory() { DllAddRef(); }
    ~UnlockClassFactory() { DllRelease(); }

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
        AllConnectProvider* p = new (std::nothrow) AllConnectProvider();
        if (!p) return E_OUTOFMEMORY;
        HRESULT hr = p->QueryInterface(riid, ppv);
        p->Release();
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

BOOL APIENTRY DllMain(HMODULE hModule, DWORD reason, LPVOID) {
    if (reason == DLL_PROCESS_ATTACH) {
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
    if (!IsEqualCLSID(rclsid, CLSID_AllConnectUnlock)) {
        return CLASS_E_CLASSNOTAVAILABLE;
    }
    UnlockClassFactory* f = new (std::nothrow) UnlockClassFactory();
    if (!f) return E_OUTOFMEMORY;
    HRESULT hr = f->QueryInterface(riid, ppv);
    f->Release();
    return hr;
}

STDAPI DllRegisterServer() {
    wchar_t modulePath[MAX_PATH] = {};
    if (!GetModuleFileNameW(g_hModule, modulePath, MAX_PATH)) {
        return HRESULT_FROM_WIN32(GetLastError());
    }

    const wchar_t* desc = L"All Connect Biometric Unlock";
    const wchar_t* model = L"Apartment";
    const wchar_t* clsidKey = L"CLSID\\" AC_UNLOCK_CLSID_STR;
    const wchar_t* inprocKey = L"CLSID\\" AC_UNLOCK_CLSID_STR L"\\InprocServer32";
    const wchar_t* cpKey = L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Authentication\\Credential Providers\\" AC_UNLOCK_CLSID_STR;

    HKEY hKey = nullptr;
    LONG err = RegCreateKeyExW(HKEY_CLASSES_ROOT, clsidKey, 0, nullptr, 0, KEY_WRITE, nullptr, &hKey, nullptr);
    if (err != ERROR_SUCCESS) return HRESULT_FROM_WIN32(err);
    RegSetValueExW(hKey, nullptr, 0, REG_SZ, (const BYTE*)desc, (DWORD)((wcslen(desc) + 1) * sizeof(wchar_t)));
    RegCloseKey(hKey);

    err = RegCreateKeyExW(HKEY_CLASSES_ROOT, inprocKey, 0, nullptr, 0, KEY_WRITE, nullptr, &hKey, nullptr);
    if (err != ERROR_SUCCESS) return HRESULT_FROM_WIN32(err);
    RegSetValueExW(hKey, nullptr, 0, REG_SZ, (const BYTE*)modulePath, (DWORD)((wcslen(modulePath) + 1) * sizeof(wchar_t)));
    RegSetValueExW(hKey, L"ThreadingModel", 0, REG_SZ, (const BYTE*)model, (DWORD)((wcslen(model) + 1) * sizeof(wchar_t)));
    RegCloseKey(hKey);

    err = RegCreateKeyExW(HKEY_LOCAL_MACHINE, cpKey, 0, nullptr, 0, KEY_WRITE, nullptr, &hKey, nullptr);
    if (err != ERROR_SUCCESS) return HRESULT_FROM_WIN32(err);
    RegSetValueExW(hKey, nullptr, 0, REG_SZ, (const BYTE*)desc, (DWORD)((wcslen(desc) + 1) * sizeof(wchar_t)));
    RegCloseKey(hKey);

    return S_OK;
}

STDAPI DllUnregisterServer() {
    RegDeleteTreeW(HKEY_LOCAL_MACHINE, L"SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Authentication\\Credential Providers\\" AC_UNLOCK_CLSID_STR);
    RegDeleteTreeW(HKEY_CLASSES_ROOT, L"CLSID\\" AC_UNLOCK_CLSID_STR);
    return S_OK;
}
