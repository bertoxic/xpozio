#include "desktop_input.h"
#include "desktop_target.h"

#include <uiautomation.h>
#include <wrl/client.h>

#include <map>
#include <vector>

namespace {
using Map = flutter::EncodableMap;
using Value = flutter::EncodableValue;
using Microsoft::WRL::ComPtr;

const Value* Get(const Map& args, const char* key) {
  const auto found = args.find(Value(key));
  return found == args.end() ? nullptr : &found->second;
}

int64_t Number(const Map& args, const char* key) {
  const auto* value = Get(args, key);
  if (const auto* number = std::get_if<int64_t>(value)) return *number;
  if (const auto* number = std::get_if<int32_t>(value)) return *number;
  return -1;
}

std::string Text(const Map& args, const char* key) {
  const auto* text = std::get_if<std::string>(Get(args, key));
  return text ? *text : std::string{};
}

bool IsAuthorized(HWND window, const Map& args, DesktopTarget& target) {
  return ReadDesktopTarget(window, target) &&
         target.process != GetCurrentProcessId() &&
         static_cast<int64_t>(target.process) == Number(args, "process") &&
         static_cast<int64_t>(target.created) == Number(args, "created") &&
         DesktopUtf8(target.title) == Text(args, "title") &&
         target.area.right - target.area.left == Number(args, "width") &&
         target.area.bottom - target.area.top == Number(args, "height");
}

bool SafeFocus(HWND window, DWORD thread) {
  GUITHREADINFO info{};
  info.cbSize = sizeof(info);
  if (!GetGUIThreadInfo(thread, &info) || !info.hwndFocus ||
      GetAncestor(info.hwndFocus, GA_ROOT) != window) return false;
  ComPtr<IUIAutomation> automation;
  ComPtr<IUIAutomationElement> element;
  BOOL password = FALSE;
  return SUCCEEDED(CoCreateInstance(CLSID_CUIAutomation8, nullptr, CLSCTX_INPROC_SERVER,
                                    IID_PPV_ARGS(&automation))) &&
         SUCCEEDED(automation->GetFocusedElement(&element)) && element &&
         SUCCEEDED(element->get_CurrentIsPassword(&password)) && !password;
}

std::string Keyboard(HWND window, DWORD thread, const Map& args,
                     bool typing, std::vector<INPUT>& inputs) {
  if (!SafeFocus(window, thread)) return "Focus an accessible, non-password control and observe again.";
  const auto press = [&](WORD key, WORD scan, DWORD flags) {
    INPUT input{};
    input.type = INPUT_KEYBOARD;
    input.ki.wVk = key;
    input.ki.wScan = scan;
    input.ki.dwFlags = flags;
    inputs.push_back(input);
    input.ki.dwFlags |= KEYEVENTF_KEYUP;
    inputs.push_back(input);
  };
  if (typing) {
    const auto text = Text(args, "text");
    if (text.empty() || text.size() > 2000) return "Type 1 to 500 characters at a time.";
    const int bytes = static_cast<int>(text.size());
    const int length = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                           text.data(), bytes, nullptr, 0);
    if (length <= 0 || length > 500) return "Type 1 to 500 characters at a time.";
    std::wstring words(length, L'\0');
    MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, text.data(), bytes, words.data(), length);
    if (std::any_of(words.begin(), words.end(), [](wchar_t value) {
          return value < 32 || (value >= 0x7f && value <= 0x9f);
        })) return "Use one line of plain text.";
    for (const auto value : words) press(0, static_cast<WORD>(value), KEYEVENTF_UNICODE);
  } else {
    static const std::map<std::string, int> allowed{
      {"Tab", VK_TAB}, {"Enter", VK_RETURN}, {"Escape", VK_ESCAPE},
      {"Up", VK_UP}, {"Down", VK_DOWN}, {"Left", VK_LEFT}, {"Right", VK_RIGHT},
      {"Space", VK_SPACE}, {"Backspace", VK_BACK}, {"PageUp", VK_PRIOR},
      {"PageDown", VK_NEXT}, {"Home", VK_HOME}, {"End", VK_END},
    };
    const auto found = allowed.find(Text(args, "key"));
    if (found == allowed.end()) return "Choose a supported navigation key.";
    const auto value = found->second;
    press(static_cast<WORD>(value), 0,
          value >= VK_PRIOR && value <= VK_DOWN ? KEYEVENTF_EXTENDEDKEY : 0);
  }
  return {};
}

std::string Pointer(HWND window, RECT area, const Map& args,
                    const std::string& kind, std::vector<INPUT>& inputs) {
  const auto x = Number(args, "x");
  const auto y = Number(args, "y");
  if (x < 0 || y < 0 || x >= area.right - area.left || y >= area.bottom - area.top) {
    return "The target is outside the approved window.";
  }
  const POINT point{area.left + static_cast<LONG>(x), area.top + static_cast<LONG>(y)};
  if (GetAncestor(WindowFromPoint(point), GA_ROOT) != window) {
    return "Another window covers the approved target.";
  }
  const int left = GetSystemMetrics(SM_XVIRTUALSCREEN);
  const int top = GetSystemMetrics(SM_YVIRTUALSCREEN);
  const int width = GetSystemMetrics(SM_CXVIRTUALSCREEN);
  const int height = GetSystemMetrics(SM_CYVIRTUALSCREEN);
  if (width < 2 || height < 2 || point.x < left || point.y < top ||
      point.x >= left + width || point.y >= top + height) return "The target is off screen.";
  const auto mouse = [&](DWORD flags, DWORD data = 0, POINT at = {}) {
    INPUT input{};
    input.type = INPUT_MOUSE;
    input.mi.dwFlags = flags;
    input.mi.mouseData = data;
    if ((flags & MOUSEEVENTF_ABSOLUTE) != 0) {
      input.mi.dx = MulDiv(at.x - left, 65535, width - 1);
      input.mi.dy = MulDiv(at.y - top, 65535, height - 1);
    }
    inputs.push_back(input);
  };
  constexpr DWORD move = MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK;
  mouse(move, 0, point);
  if (kind == "scroll") {
    const auto delta = Number(args, "delta");
    if (delta != -120 && delta != 120) return "Choose one scroll step up or down.";
    mouse(MOUSEEVENTF_WHEEL, static_cast<DWORD>(delta));
  } else if (kind == "drag") {
    const auto end_x = Number(args, "end_x");
    const auto end_y = Number(args, "end_y");
    if (end_x < 0 || end_y < 0 || end_x >= area.right - area.left ||
        end_y >= area.bottom - area.top || (end_x == x && end_y == y)) {
      return "Choose a distinct destination inside the approved window.";
    }
    const POINT end{area.left + static_cast<LONG>(end_x), area.top + static_cast<LONG>(end_y)};
    mouse(MOUSEEVENTF_LEFTDOWN);
    for (int step = 1; step <= 18; ++step) {
      const POINT next{point.x + MulDiv(end.x - point.x, step, 18),
                       point.y + MulDiv(end.y - point.y, step, 18)};
      if (next.x < left || next.y < top || next.x >= left + width ||
          next.y >= top + height || GetAncestor(WindowFromPoint(next), GA_ROOT) != window) {
        return "The drag path crosses an unapproved or covered area.";
      }
      mouse(move, 0, next);
    }
    mouse(MOUSEEVENTF_LEFTUP);
  } else if (kind == "right_click") {
    mouse(MOUSEEVENTF_RIGHTDOWN);
    mouse(MOUSEEVENTF_RIGHTUP);
  } else {
    mouse(MOUSEEVENTF_LEFTDOWN);
    mouse(MOUSEEVENTF_LEFTUP);
    if (kind == "double_click") {
      mouse(MOUSEEVENTF_LEFTDOWN);
      mouse(MOUSEEVENTF_LEFTUP);
    }
  }
  return {};
}
}  // namespace

HWND AuthorizedDesktopWindow(const Map& args) {
  const auto window = reinterpret_cast<HWND>(Number(args, "id"));
  DesktopTarget target;
  return IsAuthorized(window, args, target) ? window : nullptr;
}

std::string PerformDesktopInput(HWND window, const Map& args) {
  const auto kind = Text(args, "kind");
  const bool keyboard = kind == "type" || kind == "key";
  if (!keyboard && kind != "click" && kind != "double_click" &&
      kind != "right_click" && kind != "drag" && kind != "scroll") {
    return "Choose a supported desktop action.";
  }
  if (GetForegroundWindow() != window && !SetForegroundWindow(window)) {
    return "Windows could not focus the authorized app.";
  }
  DesktopTarget target;
  if (GetForegroundWindow() != window || !IsAuthorized(window, args, target)) {
    return "The authorized window or its focus changed. Observe it again.";
  }
  static constexpr const wchar_t* browsers[] = {
      L"msedge.exe", L"chrome.exe", L"firefox.exe", L"brave.exe",
      L"opera.exe", L"vivaldi.exe", L"msedgewebview2.exe",
  };
  if (std::any_of(std::begin(browsers), std::end(browsers),
                  [&](const wchar_t* name) { return target.image == name; })) {
    return "Use the browser and Web forms workflows for web interactions.";
  }
  for (const int key : {VK_SHIFT, VK_CONTROL, VK_MENU, VK_LWIN, VK_RWIN}) {
    if (GetAsyncKeyState(key) < 0) return "Release modifier keys before approving this action.";
  }
  std::vector<INPUT> inputs;
  const auto error = keyboard ? Keyboard(window, target.thread, args, kind == "type", inputs)
                              : Pointer(window, target.area, args, kind, inputs);
  if (!error.empty()) return error;
  if (GetForegroundWindow() != window) return "The authorized app lost focus.";
  const auto count = static_cast<UINT>(inputs.size());
  const auto sent = SendInput(count, inputs.data(), sizeof(INPUT));
  if (sent != count) {
    if (sent > 1 && kind == "drag") {
      INPUT release{};
      release.type = INPUT_MOUSE;
      release.mi.dwFlags = MOUSEEVENTF_LEFTUP;
      SendInput(1, &release, sizeof(INPUT));
    }
    return "Windows did not confirm the input. Check the app before trying again.";
  }
  return {};
}
