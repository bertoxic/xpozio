#include <windows.h>
#include <appmodel.h>
#include <shellapi.h>
#include <shlobj.h>

#include <filesystem>
#include <string>
#include <algorithm>

#include "installed_apps.h"

namespace {
constexpr wchar_t kOutputFolder[] = L"windows-output";

bool OrdinaryPath(const std::filesystem::path& path, bool directory) {
  const DWORD attributes = GetFileAttributesW(path.c_str());
  return attributes != INVALID_FILE_ATTRIBUTES &&
         !(attributes & FILE_ATTRIBUTE_REPARSE_POINT) &&
         ((attributes & FILE_ATTRIBUTE_DIRECTORY) != 0) == directory;
}

bool ValidTarget(const std::filesystem::path& path, bool directory) {
  if (!path.is_absolute() || path.native().find(L'"') != std::wstring::npos) return false;
  if (directory) {
    return path.filename() == kOutputFolder && OrdinaryPath(path, true);
  }
  const auto filename = path.stem().wstring();
  return path.parent_path().filename() == kOutputFolder &&
         path.extension() == L".bmp" && filename.size() == 31 &&
         filename.rfind(L"Xpozio-", 0) == 0 &&
         filename.find_first_not_of(L"0123456789abcdef", 7) == std::wstring::npos &&
         OrdinaryPath(path.parent_path(), true) && OrdinaryPath(path, false);
}

bool OpenExplorer(const std::filesystem::path& path, bool directory) {
  const auto folder = directory ? path : path.parent_path();
  PIDLIST_ABSOLUTE folder_item = nullptr;
  if (FAILED(SHParseDisplayName(folder.c_str(), nullptr, &folder_item, 0, nullptr))) return false;
  PIDLIST_ABSOLUTE file_item = nullptr;
  HRESULT result;
  if (directory) {
    result = SHOpenFolderAndSelectItems(folder_item, 0, nullptr, 0);
  } else if (SUCCEEDED(SHParseDisplayName(path.c_str(), nullptr, &file_item, 0, nullptr))) {
    PCUITEMID_CHILD selected = ILFindLastID(file_item);
    result = SHOpenFolderAndSelectItems(folder_item, 1, &selected, 0);
  } else {
    result = E_FAIL;
  }
  CoTaskMemFree(file_item);
  CoTaskMemFree(folder_item);
  return SUCCEEDED(result);
}

bool StartPaint(const std::filesystem::path& app,
                const std::filesystem::path& image, bool packaged) {
  auto command = L"\"" + app.wstring() + L"\"";
  if (!image.empty()) command += L" \"" + image.wstring() + L"\"";
  STARTUPINFOW startup{};
  startup.cb = sizeof(startup);
  PROCESS_INFORMATION process{};
  if (!CreateProcessW(app.c_str(), command.data(), nullptr, nullptr, FALSE, 0,
                      nullptr, nullptr, &startup, &process)) {
    return false;
  }
  wchar_t family[128]{};
  UINT32 length = ARRAYSIZE(family);
  const bool identified = !packaged ||
      (GetPackageFamilyName(process.hProcess, &length, family) == ERROR_SUCCESS &&
       std::wstring(family) == L"Microsoft.Paint_8wekyb3d8bbwe");
  CloseHandle(process.hThread);
  CloseHandle(process.hProcess);
  return identified;
}

bool OpenPaint(const std::filesystem::path& path) {
  PWSTR local_data = nullptr;
  if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &local_data))) {
    const auto alias = std::filesystem::path(local_data) /
                       L"Microsoft" / L"WindowsApps" / L"mspaint.exe";
    CoTaskMemFree(local_data);
    WIN32_FIND_DATAW data{};
    const HANDLE found = FindFirstFileW(alias.c_str(), &data);
    if (found != INVALID_HANDLE_VALUE) {
      FindClose(found);
      if ((data.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) &&
          data.dwReserved0 == IO_REPARSE_TAG_APPEXECLINK &&
          StartPaint(alias, path, true)) {
        return true;
      }
    }
  }
  wchar_t system[MAX_PATH]{};
  const UINT size = GetSystemDirectoryW(system, ARRAYSIZE(system));
  if (size == 0 || size >= ARRAYSIZE(system)) return false;
  const auto app = std::filesystem::path(system) / L"mspaint.exe";
  return OrdinaryPath(app, false) && StartPaint(app, path, false);
}

bool OpenWebPage(const std::wstring& mode, const std::wstring& address) {
  if (address.rfind(L"https://", 0) != 0 || address.size() > 2048 ||
      std::any_of(address.begin(), address.end(), [](wchar_t value) {
        return value <= 32 || value == L'"' || value == L'\\';
      })) return false;
  if (mode == L"browse-system") {
    return reinterpret_cast<INT_PTR>(ShellExecuteW(
        nullptr, L"open", address.c_str(), nullptr, nullptr, SW_SHOWNORMAL)) > 32;
  }
  const wchar_t* relative = mode == L"browse-chrome"
      ? L"Google\\Chrome\\Application\\chrome.exe"
      : L"Microsoft\\Edge\\Application\\msedge.exe";
  for (const auto* folder : {&FOLDERID_ProgramFiles, &FOLDERID_ProgramFilesX86,
                             &FOLDERID_LocalAppData}) {
    PWSTR root = nullptr;
    if (FAILED(SHGetKnownFolderPath(*folder, 0, nullptr, &root))) continue;
    const auto executable = std::filesystem::path(root) / relative;
    CoTaskMemFree(root);
    if (!OrdinaryPath(executable, false)) continue;
    const auto arguments = L"\"" + address + L"\"";
    if (reinterpret_cast<INT_PTR>(ShellExecuteW(
        nullptr, L"open", executable.c_str(), arguments.c_str(), nullptr,
        SW_SHOWNORMAL)) > 32) return true;
  }
  return false;
}

bool Launch(const std::wstring& mode) {
  if (mode == L"launch-paint") return OpenPaint({});
  if (mode == L"launch-browser") {
    return reinterpret_cast<INT_PTR>(ShellExecuteW(
        nullptr, L"open", L"https://www.bing.com/", nullptr, nullptr, SW_SHOWNORMAL)) > 32;
  }
  const wchar_t* executable = nullptr;
  if (mode == L"launch-calculator") executable = L"calc.exe";
  if (mode == L"launch-notepad") executable = L"notepad.exe";
  if (!executable) return false;
  wchar_t system[MAX_PATH]{};
  const UINT size = GetSystemDirectoryW(system, ARRAYSIZE(system));
  if (size == 0 || size >= ARRAYSIZE(system)) return false;
  const auto app = std::filesystem::path(system) / executable;
  return reinterpret_cast<INT_PTR>(ShellExecuteW(
      nullptr, L"open", app.c_str(), nullptr, nullptr, SW_SHOWNORMAL)) > 32;
}
}  // namespace

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
  int count = 0;
  LPWSTR* values = CommandLineToArgvW(GetCommandLineW(), &count);
  if (!values) return 2;
  if ((count == 2 && std::wstring(values[1]) == L"list-installed") ||
      (count == 4 && std::wstring(values[1]) == L"launch-installed")) {
    const std::wstring id = count == 4 ? values[2] : L"";
    const std::wstring label = count == 4 ? values[3] : L"";
    LocalFree(values);
    if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) return 3;
    const int result = count == 2 ? ListInstalledApps() : OpenInstalledApp(id, label);
    CoUninitialize();
    return result;
  }
  if (count == 2) {
    const std::wstring mode(values[1]);
    LocalFree(values);
    const HRESULT initialized = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    if (FAILED(initialized)) return 3;
    const bool opened = Launch(mode);
    CoUninitialize();
    return opened ? 0 : 3;
  }
  if (count != 3) {
    LocalFree(values);
    return 2;
  }
  const std::wstring mode(values[1]);
  if (mode == L"browse-system" || mode == L"browse-chrome" || mode == L"browse-edge") {
    const std::wstring address(values[2]);
    LocalFree(values);
    if (FAILED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED))) return 3;
    const bool opened = OpenWebPage(mode, address);
    CoUninitialize();
    return opened ? 0 : 3;
  }
  std::filesystem::path path(values[2]);
  path.make_preferred();
  LocalFree(values);
  const bool directory = mode == L"explorer-folder";
  if (mode != L"paint" && mode != L"explorer-file" && !directory) return 2;
  if (!ValidTarget(path, directory)) return 2;
  const HRESULT initialized = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
  if (FAILED(initialized)) return 3;
  const bool opened = mode == L"paint" ? OpenPaint(path) : OpenExplorer(path, directory);
  CoUninitialize();
  return opened ? 0 : 3;
}
