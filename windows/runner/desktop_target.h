#ifndef RUNNER_DESKTOP_TARGET_H_
#define RUNNER_DESKTOP_TARGET_H_

#include <windows.h>

#include <algorithm>
#include <cstdint>
#include <cwctype>
#include <iterator>
#include <string>

struct DesktopTarget {
  DWORD process = 0;
  DWORD thread = 0;
  uint64_t created = 0;
  RECT area{};
  std::wstring title;
  std::wstring image;
};

inline bool ReadDesktopTarget(HWND window, DesktopTarget& target) {
  if (!IsWindowVisible(window) || IsIconic(window) ||
      GetAncestor(window, GA_ROOT) != window || GetWindow(window, GW_OWNER)) return false;
  target.thread = GetWindowThreadProcessId(window, &target.process);
  if (!target.thread || !target.process) return false;
  const HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, target.process);
  if (!process) return false;
  FILETIME created{}, exited{}, kernel{}, user{};
  wchar_t path[1024]{};
  DWORD size = ARRAYSIZE(path);
  const bool read = GetProcessTimes(process, &created, &exited, &kernel, &user) &&
                    QueryFullProcessImageNameW(process, 0, path, &size);
  CloseHandle(process);
  if (!read) return false;
  target.created = (static_cast<uint64_t>(created.dwHighDateTime) << 32) | created.dwLowDateTime;
  auto name = std::wstring(path, size);
  name = name.substr(name.find_last_of(L"\\/") + 1);
  std::transform(name.begin(), name.end(), name.begin(),
                 [](wchar_t value) { return static_cast<wchar_t>(std::towlower(value)); });
  target.image = name;
  static constexpr const wchar_t* excluded[] = {
      L"xpozio.exe", L"cmd.exe", L"powershell.exe", L"pwsh.exe",
      L"windowsterminal.exe", L"openconsole.exe", L"conhost.exe",
      L"credentialuibroker.exe", L"consent.exe", L"logonui.exe",
      L"lockapp.exe", L"securityhealthsystray.exe", L"sechealthui.exe",
      L"msiexec.exe", L"regedit.exe",
  };
  if (std::any_of(std::begin(excluded), std::end(excluded),
                  [&](const wchar_t* value) { return name == value; })) return false;
  wchar_t title[256]{};
  const int length = GetWindowTextW(window, title, ARRAYSIZE(title));
  target.title.assign(title, length);
  if (target.title.empty() || !GetClientRect(window, &target.area)) return false;
  POINT origin{0, 0};
  if (!ClientToScreen(window, &origin)) return false;
  OffsetRect(&target.area, origin.x, origin.y);
  return !IsRectEmpty(&target.area);
}

inline std::string DesktopUtf8(const std::wstring& text) {
  if (text.empty()) return {};
  const int count = static_cast<int>(text.size());
  const int bytes = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(),
                                       count, nullptr, 0, nullptr, nullptr);
  if (bytes <= 0) return {};
  std::string result(bytes, '\0');
  WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(), count,
                      result.data(), bytes, nullptr, nullptr);
  return result;
}

#endif  // RUNNER_DESKTOP_TARGET_H_
