#include "installed_apps.h"

#define STRICT_TYPED_ITEMIDS
#include <windows.h>
#include <shellapi.h>
#include <shlobj.h>
#include <shlwapi.h>
#include <wrl/client.h>

#include <memory>
#include <string_view>

namespace {
using Microsoft::WRL::ComPtr;

struct ShellFree {
  void operator()(void* item) const { CoTaskMemFree(item); }
};

std::wstring Name(IShellFolder* folder, PCUITEMID_CHILD item, SHGDNF flags) {
  STRRET name{};
  if (FAILED(folder->GetDisplayNameOf(item, flags, &name))) return {};
  PWSTR value = nullptr;
  if (FAILED(StrRetToStrW(&name, item, &value))) return {};
  const std::unique_ptr<wchar_t, ShellFree> text(value);
  if (!text) return {};
  std::wstring result(text.get());
  if (result.size() > 1024 || result.find_first_of(L"\t\r\n") != std::wstring::npos) return {};
  return result;
}

std::string ToUtf8(const std::wstring& value) {
  const auto length = static_cast<int>(value.size());
  const int bytes = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, value.data(),
                                        length, nullptr, 0, nullptr, nullptr);
  if (bytes <= 0) return {};
  std::string output(bytes, '\0');
  WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, value.data(), length,
                      output.data(), bytes, nullptr, nullptr);
  return output;
}

class AppsFolder {
 public:
  HRESULT Read() {
    PIDLIST_ABSOLUTE path = nullptr;
    HRESULT status = SHGetKnownFolderIDList(FOLDERID_AppsFolder, 0, nullptr, &path);
    if (FAILED(status)) return status;
    path_.reset(path);
    status = SHBindToObject(nullptr, path_.get(), nullptr, IID_PPV_ARGS(&folder_));
    if (FAILED(status)) return status;
    return folder_->EnumObjects(nullptr, SHCONTF_NONFOLDERS, &entries_);
  }

  HRESULT Next(PITEMID_CHILD* item) {
    return entries_ ? entries_->Next(1, item, nullptr) : S_FALSE;
  }

  std::wstring Label(PCUITEMID_CHILD item) const {
    return Name(folder_.Get(), item, SHGDN_INFOLDER);
  }

  std::wstring Id(PCUITEMID_CHILD item) const {
    return Name(folder_.Get(), item, SHGDN_INFOLDER | SHGDN_FORPARSING);
  }

  bool Open(PCUITEMID_CHILD item) const {
    const std::unique_ptr<ITEMIDLIST_ABSOLUTE, ShellFree> target(ILCombine(path_.get(), item));
    if (!target) return false;
    SHELLEXECUTEINFOW request{};
    request.cbSize = sizeof(request);
    request.fMask = SEE_MASK_INVOKEIDLIST | SEE_MASK_NOASYNC | SEE_MASK_FLAG_NO_UI;
    request.lpVerb = L"open";
    request.lpIDList = target.get();
    request.nShow = SW_SHOWNORMAL;
    return ShellExecuteExW(&request) != FALSE;
  }

 private:
  std::unique_ptr<ITEMIDLIST_ABSOLUTE, ShellFree> path_;
  ComPtr<IShellFolder> folder_;
  ComPtr<IEnumIDList> entries_;
};

bool Write(std::string_view line) {
  DWORD written = 0;
  const auto bytes = static_cast<DWORD>(line.size());
  return WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), line.data(), bytes,
                   &written, nullptr) && written == bytes;
}
}  // namespace

int ListInstalledApps() {
  AppsFolder folder;
  if (FAILED(folder.Read())) return 3;
  PITEMID_CHILD item = nullptr;
  HRESULT status;
  while ((status = folder.Next(&item)) == S_OK) {
    const std::unique_ptr<ITEMID_CHILD, ShellFree> entry(item);
    const auto id = ToUtf8(folder.Id(item));
    const auto label = ToUtf8(folder.Label(item));
    if (!id.empty() && !label.empty() && !Write(id + '\t' + label + '\n')) return 3;
  }
  return FAILED(status) ? 3 : 0;
}

int OpenInstalledApp(const std::wstring& id, const std::wstring& label) {
  if (id.empty() || label.empty()) return 4;
  AppsFolder folder;
  if (FAILED(folder.Read())) return 3;
  std::unique_ptr<ITEMID_CHILD, ShellFree> selected;
  PITEMID_CHILD item = nullptr;
  HRESULT status;
  while ((status = folder.Next(&item)) == S_OK) {
    std::unique_ptr<ITEMID_CHILD, ShellFree> entry(item);
    if (folder.Id(item) != id || folder.Label(item) != label) continue;
    if (selected) return 4;
    selected = std::move(entry);
  }
  if (FAILED(status)) return 3;
  if (!selected) return 4;
  return folder.Open(selected.get()) ? 0 : 3;
}
