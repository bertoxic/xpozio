#include "desktop_bridge.h"
#include "activity_overlay.h"
#include "desktop_input.h"
#include "desktop_target.h"

#include <dxgi.h>
#include <dwmapi.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>
#include <shellapi.h>
#include <uiautomation.h>
#include <wrl/client.h>

#include <algorithm>
#include <cstring>
#include <memory>
#include <string>
#include <vector>

namespace {
using Value = flutter::EncodableValue;
using Map = flutter::EncodableMap;
using List = flutter::EncodableList;
using Microsoft::WRL::ComPtr;

std::string Utf8(const std::wstring& text) {
  if (text.empty()) return {};
  const int length = WideCharToMultiByte(CP_UTF8, 0, text.data(),
      static_cast<int>(text.size()), nullptr, 0, nullptr, nullptr);
  std::string result(length, '\0');
  WideCharToMultiByte(CP_UTF8, 0, text.data(),
      static_cast<int>(text.size()), result.data(), length, nullptr, nullptr);
  return result;
}

std::wstring Wide(const std::string& text) {
  if (text.empty()) return {};
  const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
      text.data(), static_cast<int>(text.size()), nullptr, 0);
  std::wstring result(length, L'\0');
  MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(),
      static_cast<int>(text.size()), result.data(), length);
  return result;
}

std::string WindowTitle(HWND window) {
  wchar_t title[256]{};
  const int length = GetWindowTextW(window, title, ARRAYSIZE(title));
  return Utf8(std::wstring(title, length));
}

Value Metrics() {
  Map report;
  MEMORYSTATUSEX memory{};
  memory.dwLength = sizeof(memory);
  if (GlobalMemoryStatusEx(&memory)) {
    report[Value("memoryTotal")] = Value(static_cast<int64_t>(memory.ullTotalPhys));
    report[Value("memoryFree")] = Value(static_cast<int64_t>(memory.ullAvailPhys));
  }
  SYSTEM_INFO system{};
  GetNativeSystemInfo(&system);
  report[Value("processors")] = Value(static_cast<int>(system.dwNumberOfProcessors));
  report[Value("monitors")] = Value(GetSystemMetrics(SM_CMONITORS));
  static ULONGLONG prior_total = 0;
  static ULONGLONG prior_idle = 0;
  FILETIME idle{}, kernel{}, user{};
  if (GetSystemTimes(&idle, &kernel, &user)) {
    auto count = [](FILETIME time) {
      return (static_cast<ULONGLONG>(time.dwHighDateTime) << 32) |
             time.dwLowDateTime;
    };
    const auto total = count(kernel) + count(user);
    const auto idle_count = count(idle);
    if (prior_total > 0 && total > prior_total) {
      const double utilization = 1.0 -
          static_cast<double>(idle_count - prior_idle) / (total - prior_total);
      report[Value("cpuLoad")] = Value(std::clamp(utilization, 0.0, 1.0));
    }
    prior_total = total;
    prior_idle = idle_count;
  }
  static const List adapters = [] {
    List values;
    ComPtr<IDXGIFactory1> factory;
    if (FAILED(CreateDXGIFactory1(IID_PPV_ARGS(&factory)))) return values;
    for (UINT i = 0; i < 16; ++i) {
      ComPtr<IDXGIAdapter1> adapter;
      if (FAILED(factory->EnumAdapters1(i, &adapter))) break;
      DXGI_ADAPTER_DESC1 info{};
      if (SUCCEEDED(adapter->GetDesc1(&info)) && !(info.Flags & DXGI_ADAPTER_FLAG_SOFTWARE)) {
        values.emplace_back(Map{
          {Value("name"), Value(Utf8(info.Description))},
          {Value("dedicated"), Value(static_cast<int64_t>(info.DedicatedVideoMemory))},
        });
      }
    }
    return values;
  }();
  report[Value("gpus")] = Value(adapters);
  return Value(report);
}

BOOL CALLBACK AddWindow(HWND window, LPARAM argument) {
  auto& list = *reinterpret_cast<List*>(argument);
  if (list.size() >= 64) return FALSE;
  if (!IsWindowVisible(window) || GetWindow(window, GW_OWNER)) return TRUE;
  DWORD cloaked = 0;
  DwmGetWindowAttribute(window, DWMWA_CLOAKED, &cloaked, sizeof(cloaked));
  if (cloaked) return TRUE;
  const auto title = WindowTitle(window);
  if (title.empty()) return TRUE;
  list.emplace_back(Map{
    {Value("id"), Value(reinterpret_cast<int64_t>(window))},
    {Value("title"), Value(title)},
    {Value("minimized"), Value(IsIconic(window) != FALSE)},
  });
  return TRUE;
}

BOOL CALLBACK AddGuidedWindow(HWND window, LPARAM argument) {
  const auto style = GetWindowLongPtrW(window, GWL_EXSTYLE);
  if (window == GetShellWindow() || (style & (WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE))) {
    return TRUE;
  }
  DesktopTarget target;
  if (!ReadDesktopTarget(window, target) || target.process == GetCurrentProcessId()) return TRUE;
  return AddWindow(window, argument);
}

std::vector<uint8_t> Capture(HWND owner) {
  MONITORINFO monitor{};
  monitor.cbSize = sizeof(monitor);
  if (!GetMonitorInfoW(MonitorFromWindow(owner, MONITOR_DEFAULTTONEAREST), &monitor)) return {};
  const RECT area = monitor.rcMonitor;
  const int original_width = area.right - area.left;
  const int original_height = area.bottom - area.top;
  if (original_width < 1 || original_height < 1) return {};
  const double scale = std::min({1.0, 1200.0 / original_width, 850.0 / original_height});
  const int width = std::max(1, static_cast<int>(original_width * scale));
  const int height = std::max(1, static_cast<int>(original_height * scale));
  const size_t byte_count = static_cast<size_t>(width) * height * 4;
  BITMAPINFO bitmap{};
  bitmap.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  bitmap.bmiHeader.biWidth = width;
  bitmap.bmiHeader.biHeight = -height;
  bitmap.bmiHeader.biPlanes = 1;
  bitmap.bmiHeader.biBitCount = 32;
  bitmap.bmiHeader.biCompression = BI_RGB;
  HDC screen = GetDC(nullptr);
  if (!screen) return {};
  HDC memory = CreateCompatibleDC(screen);
  void* pixels = nullptr;
  HBITMAP image = memory ? CreateDIBSection(memory, &bitmap, DIB_RGB_COLORS,
                                            &pixels, nullptr, 0) : nullptr;
  std::vector<uint8_t> result;
  if (image) {
    HGDIOBJ old = SelectObject(memory, image);
    SetStretchBltMode(memory, HALFTONE);
    SetBrushOrgEx(memory, 0, 0, nullptr);
    if (StretchBlt(memory, 0, 0, width, height, screen, area.left, area.top,
                   original_width, original_height, SRCCOPY | CAPTUREBLT)) {
      GdiFlush();
      BITMAPFILEHEADER file{};
      file.bfType = 0x4d42;
      file.bfOffBits = sizeof(file) + sizeof(bitmap.bmiHeader);
      file.bfSize = file.bfOffBits + static_cast<DWORD>(byte_count);
      result.resize(file.bfSize);
      std::memcpy(result.data(), &file, sizeof(file));
      std::memcpy(result.data() + sizeof(file), &bitmap.bmiHeader, sizeof(bitmap.bmiHeader));
      std::memcpy(result.data() + file.bfOffBits, pixels, byte_count);
    }
    SelectObject(memory, old);
    DeleteObject(image);
  }
  if (memory) DeleteDC(memory);
  ReleaseDC(nullptr, screen);
  return result;
}

List DescribeControls(HWND target, bool deep = false) {
  List result;
  DWORD process = 0;
  GetWindowThreadProcessId(target, &process);
  if (process == GetCurrentProcessId()) return result;
  ComPtr<IUIAutomation> automation;
  if (FAILED(CoCreateInstance(CLSID_CUIAutomation8, nullptr, CLSCTX_INPROC_SERVER,
                              IID_PPV_ARGS(&automation)))) return result;
  ComPtr<IUIAutomation2> options;
  if (SUCCEEDED(automation.As(&options))) {
    options->put_ConnectionTimeout(500);
    options->put_TransactionTimeout(800);
  }
  ComPtr<IUIAutomationElement> root;
  ComPtr<IUIAutomationCacheRequest> cache;
  ComPtr<IUIAutomationCondition> filter;
  ComPtr<IUIAutomationElementArray> children;
  if (FAILED(automation->ElementFromHandle(target, &root)) ||
      FAILED(automation->CreateCacheRequest(&cache)) ||
      FAILED(automation->get_ControlViewCondition(&filter))) return result;
  cache->AddProperty(UIA_NamePropertyId);
  cache->AddProperty(UIA_LocalizedControlTypePropertyId);
  cache->AddProperty(UIA_IsEnabledPropertyId);
  cache->AddProperty(UIA_IsPasswordPropertyId);
  cache->AddProperty(UIA_BoundingRectanglePropertyId);
  if (FAILED(root->FindAllBuildCache(deep ? TreeScope_Descendants : TreeScope_Children,
                                     filter.Get(), cache.Get(), &children))) {
    return result;
  }
  int count = 0;
  children->get_Length(&count);
  for (int i = 0; i < std::min(count, deep ? 120 : 50); ++i) {
    ComPtr<IUIAutomationElement> element;
    if (FAILED(children->GetElement(i, &element))) continue;
    BOOL password = FALSE;
    BOOL enabled = FALSE;
    BSTR name = nullptr, type = nullptr;
    RECT bounds{};
    element->get_CachedIsPassword(&password);
    if (password && deep) continue;
    if (!password) element->get_CachedName(&name);
    element->get_CachedLocalizedControlType(&type);
    element->get_CachedIsEnabled(&enabled);
    element->get_CachedBoundingRectangle(&bounds);
    result.emplace_back(Map{
      {Value("id"), Value(i + 1)},
      {Value("name"), Value(name ? Utf8(std::wstring(name, std::min(SysStringLen(name), 200u))) : "")},
      {Value("type"), Value(type ? Utf8(type) : "")},
      {Value("enabled"), Value(enabled != FALSE)},
      {Value("bounds"), Value(List{Value(static_cast<int>(bounds.left)),
                                  Value(static_cast<int>(bounds.top)),
                                  Value(static_cast<int>(bounds.right)),
                                  Value(static_cast<int>(bounds.bottom))})},
    });
    SysFreeString(name);
    SysFreeString(type);
  }
  return result;
}

HWND WindowArgument(const Value* argument) {
  if (argument == nullptr) return nullptr;
  if (const auto* id = std::get_if<int64_t>(argument)) return reinterpret_cast<HWND>(*id);
  if (const auto* id = std::get_if<int32_t>(argument)) return reinterpret_cast<HWND>(static_cast<int64_t>(*id));
  return nullptr;
}
}  // namespace

void RegisterDesktopBridge(flutter::BinaryMessenger* messenger, HWND owner) {
  flutter::MethodChannel<> channel(messenger, "xpozio/windows", &flutter::StandardMethodCodec::GetInstance());
  auto overlay = std::make_shared<ActivityOverlay>(owner);
  channel.SetMethodCallHandler([owner, overlay](const flutter::MethodCall<>& call,
                                       std::unique_ptr<flutter::MethodResult<>> result) {
    if (call.method_name() == "activity") {
      const auto* text = call.arguments() ? std::get_if<std::string>(call.arguments()) : nullptr;
      if (text && text->size() > 220) {
        result->Error("activity", "The activity label is too long.");
      } else if (!overlay->SetActivity(text ? Wide(*text) : L"")) {
        result->Error("activity", "Windows could not display the activity overlay.");
      } else {
        result->Success();
      }
    } else if (call.method_name() == "appearance") {
      const auto* args = call.arguments() ? std::get_if<List>(call.arguments()) : nullptr;
      const auto* dark = args && args->size() == 3 ? std::get_if<bool>(&args->at(0)) : nullptr;
      const auto* background = dark ? std::get_if<int32_t>(&args->at(1)) : nullptr;
      const auto* foreground = dark ? std::get_if<int32_t>(&args->at(2)) : nullptr;
      if (!dark || !background || !foreground) {
        result->Error("appearance", "The window appearance was invalid.");
        return;
      }
      const BOOL use_dark = *dark ? TRUE : FALSE;
      const auto caption_color = [](int32_t rgb) {
        return RGB((rgb >> 16) & 0xff, (rgb >> 8) & 0xff, rgb & 0xff);
      };
      const COLORREF caption = caption_color(*background);
      const COLORREF text = caption_color(*foreground);
      DwmSetWindowAttribute(owner, DWMWA_USE_IMMERSIVE_DARK_MODE, &use_dark, sizeof(use_dark));
      DwmSetWindowAttribute(owner, DWMWA_CAPTION_COLOR, &caption, sizeof(caption));
      DwmSetWindowAttribute(owner, DWMWA_TEXT_COLOR, &text, sizeof(text));
      result->Success();
    } else if (call.method_name() == "metrics") {
      result->Success(Metrics());
    } else if (call.method_name() == "windows" || call.method_name() == "guideWindows") {
      List windows;
      EnumWindows(call.method_name() == "guideWindows" ? AddGuidedWindow : AddWindow,
                  reinterpret_cast<LPARAM>(&windows));
      result->Success(Value(windows));
    } else if (call.method_name() == "capture") {
      auto image = Capture(owner);
      if (image.empty()) result->Error("capture", "The monitor capture was unavailable.");
      else result->Success(Value(std::move(image)));
    } else if (call.method_name() == "guideInput" || call.method_name() == "guideInspect") {
      const auto* args = call.arguments() ? std::get_if<Map>(call.arguments()) : nullptr;
      const auto window = args ? AuthorizedDesktopWindow(*args) : nullptr;
      if (!window) {
        result->Error("desktop-target", "The selected window changed. Observe it again.");
      } else if (call.method_name() == "guideInspect") {
        result->Success(Value(DescribeControls(window, true)));
      } else {
        const auto error = PerformDesktopInput(window, *args);
        if (error.empty()) result->Success();
        else result->Error("desktop-input", error);
      }
    } else if (call.method_name() == "inspect" || call.method_name() == "focus") {
      const HWND target = WindowArgument(call.arguments());
      if (!IsWindow(target) || !IsWindowVisible(target)) {
        result->Error("window", "The selected window is no longer available.");
      } else if (call.method_name() == "inspect") {
        result->Success(Value(DescribeControls(target)));
      } else {
        if (IsIconic(target)) ShowWindow(target, SW_RESTORE);
        result->Success(Value(SetForegroundWindow(target) != FALSE));
      }
    } else if (call.method_name() == "browse") {
      const auto* url = call.arguments() ? std::get_if<std::string>(call.arguments()) : nullptr;
      if (!url || url->rfind("https://", 0) != 0 || url->size() > 2048) {
        result->Error("url", "Enter a valid HTTPS URL.");
        return;
      }
      const auto wide = Wide(*url);
      const auto status = reinterpret_cast<INT_PTR>(
          ShellExecuteW(owner, L"open", wide.c_str(), nullptr, nullptr, SW_SHOWNORMAL));
      if (status <= 32) result->Error("browser", "Windows could not open the browser.");
      else result->Success();
    } else {
      result->NotImplemented();
    }
  });
}
