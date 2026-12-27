#include <flutter/dart_project.h>
#include <flutter/flutter_view_controller.h>
#include <windows.h>
#include <shlobj.h>

#include <string>

#include "flutter_window.h"
#include "utils.h"

namespace {
constexpr ULONG_PTR kAllConnectUriCopyDataTag = 0x4143544C;  // 'ACTL'
constexpr wchar_t kSingleInstanceMutexName[] = L"Local\\AllConnectWindowsSingleInstance";

bool SetRegSzIfChanged(const wchar_t* subkey, const wchar_t* name, const std::wstring& value) {
  wchar_t existing[1024] = {};
  DWORD existingBytes = sizeof(existing);
  DWORD type = 0;
  if (::RegGetValueW(HKEY_CURRENT_USER, subkey, name, RRF_RT_REG_SZ, &type, existing, &existingBytes) == ERROR_SUCCESS) {
    if (value == existing) return false;
  }
  HKEY hKey = nullptr;
  if (::RegCreateKeyExW(HKEY_CURRENT_USER, subkey, 0, nullptr, 0, KEY_SET_VALUE, nullptr, &hKey, nullptr) == ERROR_SUCCESS) {
    const DWORD bytes = static_cast<DWORD>((value.size() + 1) * sizeof(wchar_t));
    ::RegSetValueExW(hKey, name, 0, REG_SZ, reinterpret_cast<const BYTE*>(value.c_str()), bytes);
    ::RegCloseKey(hKey);
    return true;
  }
  return false;
}

void RegisterCurrentUserTelProtocol() {
  wchar_t exeBuf[MAX_PATH] = {};
  DWORD len = ::GetModuleFileNameW(nullptr, exeBuf, MAX_PATH);
  if (len == 0 || len >= MAX_PATH) return;
  std::wstring exePath(exeBuf, len);
  std::wstring cmdVal = L"\"" + exePath + L"\" \"%1\"";
  std::wstring iconVal = exePath + L",0";
  bool changed = false;

  changed |= SetRegSzIfChanged(L"Software\\Classes\\AllConnect.tel", L"", L"URL:All Connect Tel Protocol");
  changed |= SetRegSzIfChanged(L"Software\\Classes\\AllConnect.tel", L"URL Protocol", L"");
  changed |= SetRegSzIfChanged(L"Software\\Classes\\AllConnect.tel", L"FriendlyTypeName", L"All Connect");
  changed |= SetRegSzIfChanged(L"Software\\Classes\\AllConnect.tel\\Application", L"ApplicationName", L"All Connect");
  changed |= SetRegSzIfChanged(L"Software\\Classes\\AllConnect.tel\\Application", L"ApplicationDescription", L"Place phone calls via All Connect");
  changed |= SetRegSzIfChanged(L"Software\\Classes\\AllConnect.tel\\Application", L"ApplicationIcon", iconVal);
  changed |= SetRegSzIfChanged(L"Software\\Classes\\AllConnect.tel\\DefaultIcon", L"", iconVal);
  changed |= SetRegSzIfChanged(L"Software\\Classes\\AllConnect.tel\\shell\\open\\command", L"", cmdVal);
  changed |= SetRegSzIfChanged(L"Software\\Classes\\tel\\OpenWithProgids", L"AllConnect.tel", L"");

  changed |= SetRegSzIfChanged(L"Software\\Classes\\AllConnect.callto", L"", L"URL:All Connect CallTo Protocol");
  changed |= SetRegSzIfChanged(L"Software\\Classes\\AllConnect.callto", L"URL Protocol", L"");
  changed |= SetRegSzIfChanged(L"Software\\Classes\\AllConnect.callto", L"FriendlyTypeName", L"All Connect");
  changed |= SetRegSzIfChanged(L"Software\\Classes\\AllConnect.callto\\Application", L"ApplicationName", L"All Connect");
  changed |= SetRegSzIfChanged(L"Software\\Classes\\AllConnect.callto\\Application", L"ApplicationDescription", L"Place phone calls via All Connect");
  changed |= SetRegSzIfChanged(L"Software\\Classes\\AllConnect.callto\\Application", L"ApplicationIcon", iconVal);
  changed |= SetRegSzIfChanged(L"Software\\Classes\\AllConnect.callto\\DefaultIcon", L"", iconVal);
  changed |= SetRegSzIfChanged(L"Software\\Classes\\AllConnect.callto\\shell\\open\\command", L"", cmdVal);
  changed |= SetRegSzIfChanged(L"Software\\Classes\\callto\\OpenWithProgids", L"AllConnect.callto", L"");

  changed |= SetRegSzIfChanged(L"Software\\All Connect\\Capabilities", L"ApplicationName", L"All Connect");
  changed |= SetRegSzIfChanged(L"Software\\All Connect\\Capabilities", L"ApplicationDescription", L"All Connect cross-device phone dialer & companion");
  changed |= SetRegSzIfChanged(L"Software\\All Connect\\Capabilities\\URLAssociations", L"tel", L"AllConnect.tel");
  changed |= SetRegSzIfChanged(L"Software\\All Connect\\Capabilities\\URLAssociations", L"callto", L"AllConnect.callto");
  changed |= SetRegSzIfChanged(L"Software\\RegisteredApplications", L"All Connect", L"Software\\All Connect\\Capabilities");

  if (changed) {
    ::SHChangeNotify(SHCNE_ASSOCCHANGED, SHCNF_IDLIST, nullptr, nullptr);
  }
}
}

int APIENTRY wWinMain(_In_ HINSTANCE instance, _In_opt_ HINSTANCE prev,
                      _In_ wchar_t *command_line, _In_ int show_command) {
  // Attach to console when present (e.g., 'flutter run') or create a
  // new console when running with a debugger.
  if (!::AttachConsole(ATTACH_PARENT_PROCESS) && ::IsDebuggerPresent()) {
    CreateAndAttachConsole();
  }

  std::vector<std::string> command_line_arguments =
      GetCommandLineArguments();

  // Auto-register HKCU tel: / callto: protocol handlers for the running exe (zero UAC).
  RegisterCurrentUserTelProtocol();

  // Single-instance check: forward tel:/callto: URIs to running All Connect window.
  HANDLE instance_mutex = ::CreateMutexW(nullptr, TRUE, kSingleInstanceMutexName);
  if (instance_mutex != nullptr && ::GetLastError() == ERROR_ALREADY_EXISTS) {
    HWND existing = ::FindWindowW(L"FLUTTER_RUNNER_WIN32_WINDOW", L"All Connect");
    if (existing != nullptr) {
      ::ShowWindow(existing, SW_SHOW);
      if (::IsIconic(existing)) {
        ::ShowWindow(existing, SW_RESTORE);
      }
      ::SetForegroundWindow(existing);
      for (const auto& arg : command_line_arguments) {
        if (arg.rfind("tel:", 0) == 0 || arg.rfind("callto:", 0) == 0 ||
            arg.rfind("TEL:", 0) == 0 || arg.rfind("CALLTO:", 0) == 0) {
          COPYDATASTRUCT cds{};
          cds.dwData = kAllConnectUriCopyDataTag;
          cds.cbData = static_cast<DWORD>(arg.size() + 1);
          cds.lpData = const_cast<char*>(arg.c_str());
          DWORD_PTR ignore = 0;
          ::SendMessageTimeoutW(existing, WM_COPYDATA, 0,
                                reinterpret_cast<LPARAM>(&cds),
                                SMTO_ABORTIFHUNG, 2000, &ignore);
          break;
        }
      }
    }
    ::CloseHandle(instance_mutex);
    return EXIT_SUCCESS;
  }

  // Initialize COM, so that it is available for use in the library and/or
  // plugins.
  ::CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

  flutter::DartProject project(L"data");
  project.set_dart_entrypoint_arguments(std::move(command_line_arguments));

  FlutterWindow window(project);
  Win32Window::Point origin(10, 10);
  Win32Window::Size size(1280, 720);
  if (!window.Create(L"All Connect", origin, size)) {
    if (instance_mutex != nullptr) ::CloseHandle(instance_mutex);
    return EXIT_FAILURE;
  }
  window.SetQuitOnClose(true);

  ::MSG msg;
  while (::GetMessage(&msg, nullptr, 0, 0)) {
    ::TranslateMessage(&msg);
    ::DispatchMessage(&msg);
  }

  ::CoUninitialize();
  if (instance_mutex != nullptr) ::CloseHandle(instance_mutex);
  return EXIT_SUCCESS;
}
