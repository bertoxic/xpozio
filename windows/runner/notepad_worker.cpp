#include <windows.h>
#include <appmodel.h>
#include <shellapi.h>

#include <algorithm>
#include <filesystem>
#include <string>
#include <vector>

namespace {
constexpr wchar_t kNotepadPackage[] = L"Microsoft.WindowsNotepad_8wekyb3d8bbwe";

int Reply(int status, const char* text) {
  DWORD written = 0;
  WriteFile(GetStdHandle(status ? STD_ERROR_HANDLE : STD_OUTPUT_HANDLE), text,
            static_cast<DWORD>(std::char_traits<char>::length(text)), &written, nullptr);
  return status;
}

std::wstring ReadDraft() {
  char buffer[4096];
  std::string utf8;
  DWORD read = 0;
  while (ReadFile(GetStdHandle(STD_INPUT_HANDLE), buffer, sizeof(buffer), &read, nullptr) && read) {
    utf8.append(buffer, read);
    if (utf8.size() > 24000) return {};
  }
  const auto count = static_cast<int>(utf8.size());
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(), count, nullptr, 0);
  if (length < 1 || length > 12000) return {};
  std::wstring result(length, L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, utf8.data(), count, result.data(), length);
  return result.find(L'\0') == std::wstring::npos ? result : std::wstring();
}

bool IsNotepad(HWND window) {
  DWORD pid = 0;
  GetWindowThreadProcessId(window, &pid);
  HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!process) return false;
  wchar_t family[PACKAGE_FAMILY_NAME_MAX_LENGTH + 1]{};
  UINT32 size = ARRAYSIZE(family);
  const bool verified = GetPackageFamilyName(process, &size, family) == ERROR_SUCCESS &&
      std::wstring(family) == kNotepadPackage;
  CloseHandle(process);
  return verified;
}

std::wstring EditText(HWND window) {
  std::vector<wchar_t> text(24002);
  DWORD_PTR copied = 0;
  if (!SendMessageTimeoutW(window, WM_GETTEXT, text.size(), reinterpret_cast<LPARAM>(text.data()),
                           SMTO_ABORTIFHUNG | SMTO_ERRORONEXIT, 500, &copied) ||
      copied >= text.size() - 1) return {};
  std::wstring value(text.data(), copied);
  value.erase(std::remove(value.begin(), value.end(), L'\r'), value.end());
  return value;
}

struct Search {
  const std::wstring& marker;
  const std::wstring& expected;
  HWND edit = nullptr;
};

BOOL CALLBACK FindEdit(HWND child, LPARAM data) {
  auto& search = *reinterpret_cast<Search*>(data);
  wchar_t name[80]{};
  GetClassNameW(child, name, ARRAYSIZE(name));
  const std::wstring type(name);
  if ((type == L"RichEditD2DPT" || type == L"RICHEDIT50W" || type == L"Edit") &&
      IsWindowVisible(child) && IsNotepad(child)) {
    const auto observed = EditText(child);
    if (observed == search.marker || observed == search.expected) {
      search.edit = child;
      return FALSE;
    }
  }
  return TRUE;
}

BOOL CALLBACK FindOwner(HWND window, LPARAM data) {
  auto& search = *reinterpret_cast<Search*>(data);
  if (!IsWindowVisible(window) || !IsNotepad(window)) return TRUE;
  wchar_t title[256]{};
  GetWindowTextW(window, title, ARRAYSIZE(title));
  if (std::wstring(title).find(search.marker) == std::wstring::npos) return TRUE;
  EnumChildWindows(window, FindEdit, data);
  return search.edit == nullptr;
}

int EditDraft(const std::filesystem::path& file) {
  const auto marker = file.stem().wstring();
  if (!file.is_absolute() || file.extension() != L".txt" ||
      marker.size() != 31 || marker.rfind(L"Xpozio-", 0) != 0 ||
      marker.find_first_not_of(L"0123456789abcdef", 7) != std::wstring::npos ||
      file.native().find(L'"') != std::wstring::npos) {
    return Reply(2, "Expected a new Xpozio draft file.");
  }
  const auto content = ReadDraft();
  if (content.empty()) return Reply(2, "Draft text is empty or exceeds the editing limit.");
  wchar_t system[MAX_PATH]{};
  const UINT length = GetSystemDirectoryW(system, ARRAYSIZE(system));
  if (length == 0 || length >= ARRAYSIZE(system)) return Reply(3, "Windows app directory unavailable.");
  const auto application = std::filesystem::path(system) / L"notepad.exe";
  const auto argument = L"\"" + file.wstring() + L"\"";
  if (reinterpret_cast<INT_PTR>(ShellExecuteW(
        nullptr, L"open", application.c_str(), argument.c_str(), nullptr, SW_SHOWNORMAL)) <= 32) {
    return Reply(3, "Windows could not open Microsoft Notepad.");
  }
  auto expected = content;
  expected.erase(std::remove(expected.begin(), expected.end(), L'\r'), expected.end());
  Search search{marker, expected};
  for (int attempt = 0; attempt < 36 && !search.edit; ++attempt) {
    EnumWindows(FindOwner, reinterpret_cast<LPARAM>(&search));
    if (!search.edit) Sleep(150);
  }
  if (search.edit && IsNotepad(search.edit) && EditText(search.edit) == expected) {
    return Reply(0, "verified");
  }
  DWORD_PTR changed = 0;
  if (!search.edit || !IsNotepad(search.edit) || EditText(search.edit) != marker ||
      !SendMessageTimeoutW(search.edit, WM_SETTEXT, 0, reinterpret_cast<LPARAM>(content.c_str()),
                           SMTO_ABORTIFHUNG | SMTO_ERRORONEXIT, 800, &changed) || !changed) {
    return Reply(4, "Could not identify and edit the new Microsoft Notepad document.");
  }
  if (EditText(search.edit) != expected) return Reply(5, "Notepad displayed different text.");
  return Reply(0, "verified");
}
}  // namespace

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
  int count = 0;
  LPWSTR* values = CommandLineToArgvW(GetCommandLineW(), &count);
  if (!values) return 2;
  const int status = count == 2 ? EditDraft(values[1]) : 2;
  LocalFree(values);
  return status;
}
