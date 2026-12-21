#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif

#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <shellapi.h>

#include <algorithm>
#include <filesystem>
#include <sstream>
#include <string>
#include <vector>

#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.ApplicationModel.h>
#include <winrt/Windows.ApplicationModel.Activation.h>
#include <winrt/Windows.ApplicationModel.DataTransfer.h>
#include <winrt/Windows.ApplicationModel.DataTransfer.ShareTarget.h>
#include <winrt/Windows.Storage.h>
#include <winrt/Windows.Storage.Streams.h>

namespace fs = std::filesystem;

namespace {

constexpr const char* kIpcHost = "127.0.0.1";
constexpr int kIpcPort = 8767;

std::string WideToUtf8(const std::wstring& wide) {
    if (wide.empty()) return {};
    int needed = WideCharToMultiByte(CP_UTF8, 0, wide.c_str(), static_cast<int>(wide.size()), nullptr, 0, nullptr, nullptr);
    if (needed <= 0) return {};
    std::string utf8(needed, '\0');
    WideCharToMultiByte(CP_UTF8, 0, wide.c_str(), static_cast<int>(wide.size()), utf8.data(), needed, nullptr, nullptr);
    return utf8;
}

std::wstring Utf8ToWide(const std::string& utf8) {
    if (utf8.empty()) return {};
    int needed = MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), static_cast<int>(utf8.size()), nullptr, 0);
    if (needed <= 0) return {};
    std::wstring wide(needed, L'\0');
    MultiByteToWideChar(CP_UTF8, 0, utf8.c_str(), static_cast<int>(utf8.size()), wide.data(), needed);
    return wide;
}

std::string JsonEscape(const std::string& input) {
    std::string out;
    out.reserve(input.size() + 16);
    for (unsigned char ch : input) {
        switch (ch) {
            case '\"': out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\b': out += "\\b"; break;
            case '\f': out += "\\f"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            default:
                if (ch < 0x20) {
                    char buf[7];
                    snprintf(buf, sizeof(buf), "\\u%04x", ch);
                    out += buf;
                } else {
                    out.push_back(static_cast<char>(ch));
                }
                break;
        }
    }
    return out;
}

std::string ExtractJsonStringField(const std::string& json, const std::string& key) {
    std::string needle = "\"" + key + "\"";
    size_t pos = json.find(needle);
    if (pos == std::string::npos) return {};
    pos = json.find(':', pos + needle.size());
    if (pos == std::string::npos) return {};
    pos = json.find('\"', pos + 1);
    if (pos == std::string::npos) return {};
    ++pos;
    std::string out;
    bool escaped = false;
    for (; pos < json.size(); ++pos) {
        char c = json[pos];
        if (escaped) {
            switch (c) {
                case 'n': out.push_back('\n'); break;
                case 'r': out.push_back('\r'); break;
                case 't': out.push_back('\t'); break;
                default: out.push_back(c); break;
            }
            escaped = false;
        } else if (c == '\\') {
            escaped = true;
        } else if (c == '\"') {
            break;
        } else {
            out.push_back(c);
        }
    }
    return out;
}

bool ExtractJsonOk(const std::string& json) {
    size_t pos = json.find("\"ok\"");
    if (pos == std::string::npos) return false;
    pos = json.find(':', pos);
    if (pos == std::string::npos) return false;
    size_t t = json.find("true", pos);
    size_t f = json.find("false", pos);
    return t != std::string::npos && (f == std::string::npos || t < f);
}

fs::path GetExeDir() {
    wchar_t buf[MAX_PATH] = {};
    DWORD len = GetModuleFileNameW(nullptr, buf, MAX_PATH);
    if (len == 0 || len >= MAX_PATH) return fs::current_path();
    return fs::path(buf).parent_path();
}

bool SendIpcRequest(const std::string& jsonLine, std::string& responseOut, bool& connectedOut) {
    connectedOut = false;
    responseOut.clear();

    WSADATA wsa{};
    if (WSAStartup(MAKEWORD(2, 2), &wsa) != 0) {
        return false;
    }

    SOCKET sock = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (sock == INVALID_SOCKET) {
        WSACleanup();
        return false;
    }

    DWORD timeoutMs = 4500;
    setsockopt(sock, SOL_SOCKET, SO_RCVTIMEO, reinterpret_cast<const char*>(&timeoutMs), sizeof(timeoutMs));
    setsockopt(sock, SOL_SOCKET, SO_SNDTIMEO, reinterpret_cast<const char*>(&timeoutMs), sizeof(timeoutMs));

    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(kIpcPort);
    inet_pton(AF_INET, kIpcHost, &addr.sin_addr);

    if (connect(sock, reinterpret_cast<const sockaddr*>(&addr), sizeof(addr)) != 0) {
        closesocket(sock);
        WSACleanup();
        return false;
    }
    connectedOut = true;

    std::string payload = jsonLine;
    if (payload.empty() || payload.back() != '\n') {
        payload.push_back('\n');
    }
    int totalSent = 0;
    int toSend = static_cast<int>(payload.size());
    while (totalSent < toSend) {
        int sent = send(sock, payload.data() + totalSent, toSend - totalSent, 0);
        if (sent <= 0) {
            closesocket(sock);
            WSACleanup();
            return false;
        }
        totalSent += sent;
    }

    char buf[4096];
    while (true) {
        int recvd = recv(sock, buf, sizeof(buf), 0);
        if (recvd <= 0) break;
        responseOut.append(buf, recvd);
        if (responseOut.find('\n') != std::string::npos) break;
    }

    closesocket(sock);
    WSACleanup();
    return !responseOut.empty();
}

bool TryEnsureEngineRunning() {
    fs::path exeDir = GetExeDir();
    fs::path engineExe = exeDir / L"engine" / L"AllConnectEngine.exe";
    if (!fs::exists(engineExe)) {
        engineExe = exeDir / L"AllConnectEngine.exe";
    }
    if (fs::exists(engineExe)) {
        std::wstring workDir = engineExe.parent_path().wstring();
        ShellExecuteW(nullptr, L"open", engineExe.c_str(), L"--mode server", workDir.c_str(), SW_HIDE);
    }

    for (int i = 0; i < 14; ++i) {
        Sleep(250);
        std::string resp;
        bool connected = false;
        if (SendIpcRequest("{\"action\":\"ping\"}", resp, connected) && connected) {
            return true;
        }
    }
    return false;
}

void LaunchUiAppFallback() {
    fs::path exeDir = GetExeDir();
    fs::path uiExe = exeDir / L"AllConnect.exe";
    if (!fs::exists(uiExe)) {
        uiExe = exeDir.parent_path() / L"AllConnect.exe";
    }
    if (fs::exists(uiExe)) {
        ShellExecuteW(nullptr, L"open", uiExe.c_str(), nullptr, uiExe.parent_path().c_str(), SW_SHOWNORMAL);
    }
}

bool SendPayloadWithRetry(const std::string& jsonPayload, std::wstring& messageOut) {
    std::string resp;
    bool connected = false;
    SendIpcRequest(jsonPayload, resp, connected);

    if (!connected) {
        if (TryEnsureEngineRunning()) {
            SendIpcRequest(jsonPayload, resp, connected);
        }
    }

    if (!connected) {
        LaunchUiAppFallback();
        messageOut = L"All Connect PC Engine is starting. Please check your connection in All Connect and try sharing again.";
        return false;
    }

    if (ExtractJsonOk(resp)) {
        std::string msg = ExtractJsonStringField(resp, "message");
        messageOut = msg.empty() ? L"Sent to phone via All Connect." : Utf8ToWide(msg);
        return true;
    }

    std::string err = ExtractJsonStringField(resp, "message");
    if (err.empty()) {
        err = "Failed to share item to your phone. Make sure your phone is connected in All Connect.";
    }
    messageOut = Utf8ToWide(err);
    return false;
}

std::string BuildSendFilesJson(const std::vector<std::wstring>& paths) {
    std::ostringstream oss;
    oss << "{\"action\":\"send_files\",\"paths\":[";
    for (size_t i = 0; i < paths.size(); ++i) {
        if (i > 0) oss << ",";
        oss << "\"" << JsonEscape(WideToUtf8(paths[i])) << "\"";
    }
    oss << "]}";
    return oss.str();
}

std::string BuildSendLinkJson(const std::wstring& url) {
    return std::string("{\"action\":\"send_link\",\"url\":\"") + JsonEscape(WideToUtf8(url)) + "\"}";
}

std::string BuildSendTextJson(const std::wstring& text) {
    return std::string("{\"action\":\"send_text\",\"text\":\"") + JsonEscape(WideToUtf8(text)) + "\"}";
}

fs::path GetShareTempFolder() {
    wchar_t localAppData[MAX_PATH] = {};
    DWORD len = GetEnvironmentVariableW(L"LOCALAPPDATA", localAppData, MAX_PATH);
    fs::path base = (len > 0 && len < MAX_PATH) ? fs::path(localAppData) : fs::temp_directory_path();
    fs::path dir = base / L"AllConnect" / L"share_tmp";
    std::error_code ec;
    fs::create_directories(dir, ec);
    return dir;
}

}  // namespace

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
    winrt::init_apartment(winrt::apartment_type::single_threaded);

    using namespace winrt::Windows::ApplicationModel;
    using namespace winrt::Windows::ApplicationModel::Activation;
    using namespace winrt::Windows::ApplicationModel::DataTransfer;
    using namespace winrt::Windows::Storage;

    IActivatedEventArgs activatedArgs{nullptr};
    try {
        activatedArgs = AppInstance::GetActivatedEventArgs();
    } catch (...) {
        activatedArgs = nullptr;
    }

    if (activatedArgs && activatedArgs.Kind() == ActivationKind::ShareTarget) {
        auto shareArgs = activatedArgs.as<ShareTargetActivatedEventArgs>();
        auto shareOp = shareArgs.ShareOperation();
        shareOp.ReportStarted();

        bool ok = false;
        std::wstring statusMessage;
        bool handled = false;

        try {
            auto data = shareOp.Data();

            if (data.Contains(StandardDataFormats::StorageItems())) {
                auto items = data.GetStorageItemsAsync().get();
                std::vector<std::wstring> filePaths;
                StorageFolder tempStorage{nullptr};

                for (auto const& item : items) {
                    if (!item) continue;
                    std::wstring diskPath(item.Path().c_str());
                    if (!diskPath.empty() && fs::exists(fs::path(diskPath))) {
                        filePaths.push_back(diskPath);
                    } else if (auto stFile = item.try_as<StorageFile>()) {
                        if (!tempStorage) {
                            fs::path tmpDir = GetShareTempFolder();
                            tempStorage = StorageFolder::GetFolderFromPathAsync(winrt::hstring(tmpDir.wstring())).get();
                        }
                        if (tempStorage) {
                            auto copied = stFile.CopyAsync(tempStorage, stFile.Name(), NameCollisionOption::ReplaceExisting).get();
                            if (copied && !copied.Path().empty()) {
                                filePaths.emplace_back(copied.Path().c_str());
                            }
                        }
                    }
                }

                if (!filePaths.empty()) {
                    handled = true;
                    ok = SendPayloadWithRetry(BuildSendFilesJson(filePaths), statusMessage);
                } else {
                    statusMessage = L"No readable files found in share selection.";
                }
            } else if (data.Contains(StandardDataFormats::WebLink())) {
                auto uri = data.GetWebLinkAsync().get();
                if (uri) {
                    handled = true;
                    ok = SendPayloadWithRetry(BuildSendLinkJson(std::wstring(uri.AbsoluteUri().c_str())), statusMessage);
                }
            } else if (data.Contains(StandardDataFormats::Uri())) {
                auto uri = data.GetUriAsync().get();
                if (uri) {
                    handled = true;
                    ok = SendPayloadWithRetry(BuildSendLinkJson(std::wstring(uri.AbsoluteUri().c_str())), statusMessage);
                }
            } else if (data.Contains(StandardDataFormats::Text())) {
                auto txt = data.GetTextAsync().get();
                std::wstring wtxt(txt.c_str());
                if (!wtxt.empty()) {
                    handled = true;
                    ok = SendPayloadWithRetry(BuildSendTextJson(wtxt), statusMessage);
                }
            } else if (data.Contains(StandardDataFormats::Bitmap())) {
                auto streamRef = data.GetBitmapAsync().get();
                if (streamRef) {
                    auto stream = streamRef.OpenReadAsync().get();
                    auto size = static_cast<uint32_t>(std::min<uint64_t>(stream.Size(), 64ULL * 1024ULL * 1024ULL));
                    if (size > 0) {
                        Streams::Buffer buffer(size);
                        stream.ReadAsync(buffer, size, Streams::InputStreamOptions::None).get();
                        fs::path tmpFile = GetShareTempFolder() / (L"shared_image_" + std::to_wstring(GetTickCount64()) + L".png");
                        auto folder = StorageFolder::GetFolderFromPathAsync(winrt::hstring(tmpFile.parent_path().wstring())).get();
                        auto outFile = folder.CreateFileAsync(winrt::hstring(tmpFile.filename().wstring()), CreationCollisionOption::ReplaceExisting).get();
                        FileIO::WriteBufferAsync(outFile, buffer).get();
                        handled = true;
                        ok = SendPayloadWithRetry(BuildSendFilesJson({tmpFile.wstring()}), statusMessage);
                    }
                }
            }
        } catch (...) {
            statusMessage = L"Unable to read shared content from Windows.";
        }

        if (!handled && statusMessage.empty()) {
            statusMessage = L"Unsupported share content.";
        }

        if (ok) {
            shareOp.ReportCompleted();
            return 0;
        }

        shareOp.ReportCompleted();
        MessageBoxW(nullptr, statusMessage.c_str(), L"All Connect", MB_OK | MB_ICONINFORMATION | MB_TOPMOST);
        return 1;
    }

    int argc = 0;
    LPWSTR* argv = CommandLineToArgvW(GetCommandLineW(), &argc);
    if (argv && argc > 1) {
        std::vector<std::wstring> cliPaths;
        for (int i = 1; i < argc; ++i) {
            if (argv[i] && fs::exists(fs::path(argv[i]))) {
                cliPaths.emplace_back(argv[i]);
            }
        }
        LocalFree(argv);
        if (!cliPaths.empty()) {
            std::wstring msg;
            if (!SendPayloadWithRetry(BuildSendFilesJson(cliPaths), msg)) {
                MessageBoxW(nullptr, msg.c_str(), L"All Connect", MB_OK | MB_ICONINFORMATION | MB_TOPMOST);
                return 1;
            }
            return 0;
        }
    } else if (argv) {
        LocalFree(argv);
    }

    LaunchUiAppFallback();
    return 0;
}
