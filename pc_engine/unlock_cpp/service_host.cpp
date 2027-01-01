#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <string>

#pragma comment(lib, "advapi32.lib")

static const wchar_t* SERVICE_NAME = L"AllConnectUnlockService";
static SERVICE_STATUS g_status = {};
static SERVICE_STATUS_HANDLE g_statusHandle = nullptr;
static HANDLE g_stopEvent = nullptr;
static HANDLE g_childProcess = nullptr;
static CRITICAL_SECTION g_procCs;
static volatile LONG g_procCsInit = 0;

static std::wstring GetExeDir() {
    wchar_t path[MAX_PATH] = {};
    GetModuleFileNameW(nullptr, path, MAX_PATH);
    std::wstring s(path);
    size_t pos = s.find_last_of(L"\\/");
    return (pos == std::wstring::npos) ? L"." : s.substr(0, pos);
}

static std::wstring ReadServiceCmdLine() {
    // service_host.txt contains exact quoted: "<python.exe>" -u "<unlock_service.py>" --service
    std::wstring cfg = GetExeDir() + L"\\service_host.cmd.txt";
    HANDLE hFile = CreateFileW(cfg.c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, 0, nullptr);
    if (hFile == INVALID_HANDLE_VALUE) return L"";
    char buf[2048] = {};
    DWORD read = 0;
    ReadFile(hFile, buf, sizeof(buf) - 1, &read, nullptr);
    CloseHandle(hFile);
    if (read == 0) return L"";
    int wlen = MultiByteToWideChar(CP_UTF8, 0, buf, (int)read, nullptr, 0);
    std::wstring out(wlen, 0);
    MultiByteToWideChar(CP_UTF8, 0, buf, (int)read, &out[0], wlen);
    while (!out.empty() && (out.back() == L'\r' || out.back() == L'\n' || out.back() == L' ')) {
        out.pop_back();
    }
    return out;
}

static void ReportStatus(DWORD state, DWORD win32Exit, DWORD waitHint) {
    g_status.dwCurrentState = state;
    g_status.dwWin32ExitCode = win32Exit;
    g_status.dwWaitHint = waitHint;
    g_status.dwControlsAccepted = (state == SERVICE_START_PENDING) ? 0 : (SERVICE_ACCEPT_STOP | SERVICE_ACCEPT_SHUTDOWN);
    SetServiceStatus(g_statusHandle, &g_status);
}

static DWORD WINAPI ServiceCtrlHandler(DWORD ctrl, DWORD, LPVOID, LPVOID) {
    switch (ctrl) {
        case SERVICE_CONTROL_STOP:
        case SERVICE_CONTROL_SHUTDOWN:
            ReportStatus(SERVICE_STOP_PENDING, NO_ERROR, 3000);
            if (g_stopEvent) SetEvent(g_stopEvent);
            if (InterlockedCompareExchange(&g_procCsInit, 1, 1) == 1) {
                EnterCriticalSection(&g_procCs);
                if (g_childProcess) TerminateProcess(g_childProcess, 0);
                LeaveCriticalSection(&g_procCs);
            }
            return NO_ERROR;
        default:
            return NO_ERROR;
    }
}

static void WINAPI ServiceMain(DWORD, LPWSTR*) {
    if (InterlockedCompareExchange(&g_procCsInit, 1, 0) == 0) {
        InitializeCriticalSection(&g_procCs);
    }
    g_statusHandle = RegisterServiceCtrlHandlerExW(SERVICE_NAME, ServiceCtrlHandler, nullptr);
    if (!g_statusHandle) return;

    g_status.dwServiceType = SERVICE_WIN32_OWN_PROCESS;
    ReportStatus(SERVICE_START_PENDING, NO_ERROR, 3000);
    g_stopEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);

    std::wstring cmd = ReadServiceCmdLine();
    if (cmd.empty()) {
        ReportStatus(SERVICE_STOPPED, ERROR_FILE_NOT_FOUND, 0);
        return;
    }

    ReportStatus(SERVICE_RUNNING, NO_ERROR, 0);

    HANDLE hJob = CreateJobObjectW(nullptr, nullptr);
    if (hJob) {
        JOBOBJECT_EXTENDED_LIMIT_INFORMATION jeli = {};
        jeli.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE;
        SetInformationJobObject(hJob, JobObjectExtendedLimitInformation, &jeli, sizeof(jeli));
    }

    std::wstring exeDir = GetExeDir();
    while (WaitForSingleObject(g_stopEvent, 0) == WAIT_TIMEOUT) {
        STARTUPINFOW si = {};
        si.cb = sizeof(si);
        si.dwFlags = STARTF_USESHOWWINDOW;
        si.wShowWindow = SW_HIDE;
        PROCESS_INFORMATION pi = {};

        std::wstring mutableCmd = cmd;
        if (CreateProcessW(nullptr, &mutableCmd[0], nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr, exeDir.c_str(), &si, &pi)) {
            if (hJob) AssignProcessToJobObject(hJob, pi.hProcess);
            EnterCriticalSection(&g_procCs);
            g_childProcess = pi.hProcess;
            LeaveCriticalSection(&g_procCs);
            HANDLE waits[2] = { g_stopEvent, pi.hProcess };
            DWORD res = WaitForMultipleObjects(2, waits, FALSE, INFINITE);
            EnterCriticalSection(&g_procCs);
            g_childProcess = nullptr;
            LeaveCriticalSection(&g_procCs);
            CloseHandle(pi.hThread);
            CloseHandle(pi.hProcess);
            if (res == WAIT_OBJECT_0) break;
        }
        if (WaitForSingleObject(g_stopEvent, 3000) == WAIT_OBJECT_0) break;
    }

    if (hJob) CloseHandle(hJob);
    if (g_stopEvent) CloseHandle(g_stopEvent);
    ReportStatus(SERVICE_STOPPED, NO_ERROR, 0);
}

int wmain() {
    SERVICE_TABLE_ENTRYW table[] = {
        { const_cast<LPWSTR>(SERVICE_NAME), ServiceMain },
        { nullptr, nullptr }
    };
    StartServiceCtrlDispatcherW(table);
    return 0;
}
