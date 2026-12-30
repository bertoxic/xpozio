#include "activity_overlay.h"

#include <utility>

namespace {
constexpr wchar_t kClass[] = L"XpozioActivityOverlay";
constexpr UINT_PTR kPulse = 1;
constexpr COLORREF kCanvas = RGB(24, 29, 27);
constexpr COLORREF kText = RGB(237, 242, 238);
constexpr COLORREF kAccent = RGB(155, 210, 180);

int Scaled(int value, UINT dpi) {
  return MulDiv(value, static_cast<int>(dpi), 96);
}

void DrawLabel(HDC surface, const std::wstring& text, RECT rectangle,
               int height, int weight, COLORREF color) {
  const HFONT font = CreateFontW(-height, 0, 0, 0, weight, FALSE, FALSE, FALSE,
      DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
      CLEARTYPE_QUALITY, DEFAULT_PITCH, L"Segoe UI");
  const HGDIOBJ previous = font ? SelectObject(surface, font) : nullptr;
  SetTextColor(surface, color);
  DrawTextW(surface, text.c_str(), static_cast<int>(text.size()), &rectangle,
            DT_LEFT | DT_SINGLELINE | DT_VCENTER | DT_END_ELLIPSIS | DT_NOPREFIX);
  if (font) {
    if (previous) SelectObject(surface, previous);
    DeleteObject(font);
  }
}
}  // namespace

ActivityOverlay::ActivityOverlay(HWND owner) : owner_(owner) {}

ActivityOverlay::~ActivityOverlay() {
  if (window_) DestroyWindow(window_);
}

bool ActivityOverlay::SetActivity(std::wstring activity) {
  if (activity.empty()) {
    activity_.clear();
    if (window_) {
      KillTimer(window_, kPulse);
      ShowWindow(window_, SW_HIDE);
    }
    return true;
  }
  if (!window_ && !Create()) return false;
  const bool hidden = !IsWindowVisible(window_);
  activity_ = std::move(activity);
  if (hidden) {
    pulse_ = 0;
    SetTimer(window_, kPulse, 550, nullptr);
  }
  Place();
  InvalidateRect(window_, nullptr, FALSE);
  return true;
}

bool ActivityOverlay::Create() {
  const HINSTANCE module = GetModuleHandleW(nullptr);
  WNDCLASSW type{};
  type.hInstance = module;
  type.lpfnWndProc = WindowProcedure;
  type.lpszClassName = kClass;
  if (!RegisterClassW(&type) && GetLastError() != ERROR_CLASS_ALREADY_EXISTS) {
    return false;
  }
  window_ = CreateWindowExW(
      WS_EX_TOPMOST | WS_EX_TOOLWINDOW | WS_EX_NOACTIVATE |
          WS_EX_LAYERED | WS_EX_TRANSPARENT,
      kClass, L"Xpozio activity", WS_POPUP, 0, 0, 0, 0,
      nullptr, nullptr, module, this);
  if (!window_) return false;
  if (!SetLayeredWindowAttributes(window_, 0, 225, LWA_ALPHA)) {
    DestroyWindow(window_);
    window_ = nullptr;
    return false;
  }
  return true;
}

void ActivityOverlay::Place() {
  const HWND front = GetForegroundWindow();
  const HWND reference = front ? front : owner_;
  const HMONITOR monitor = MonitorFromWindow(reference, MONITOR_DEFAULTTONEAREST);
  MONITORINFO geometry{};
  geometry.cbSize = sizeof(geometry);
  if (!GetMonitorInfoW(monitor, &geometry)) return;
  const UINT dpi = GetDpiForWindow(reference);
  dpi_ = dpi ? dpi : 96;
  const int width = Scaled(318, dpi_);
  const int height = Scaled(66, dpi_);
  const int padding = Scaled(22, dpi_);
  const int x = geometry.rcWork.right - width - padding;
  const int y = geometry.rcWork.bottom - height - padding;
  RECT current{};
  GetWindowRect(window_, &current);
  if (current.right - current.left != width || current.bottom - current.top != height) {
    const int radius = Scaled(18, dpi_);
    const HRGN shape = CreateRoundRectRgn(0, 0, width + 1, height + 1, radius, radius);
    if (shape && !SetWindowRgn(window_, shape, FALSE)) DeleteObject(shape);
  }
  if (!IsWindowVisible(window_) || current.left != x || current.top != y ||
      current.right - current.left != width || current.bottom - current.top != height) {
    SetWindowPos(window_, HWND_TOPMOST, x, y, width, height,
                 SWP_NOACTIVATE | SWP_SHOWWINDOW | SWP_NOOWNERZORDER);
  }
}

void ActivityOverlay::Paint() const {
  PAINTSTRUCT work{};
  const HDC surface = BeginPaint(window_, &work);
  RECT region{};
  GetClientRect(window_, &region);
  const HBRUSH background = CreateSolidBrush(kCanvas);
  FillRect(surface, &region, background);
  DeleteObject(background);
  SetBkMode(surface, TRANSPARENT);
  const bool bright = pulse_ % 2 == 0;
  const HBRUSH dot = CreateSolidBrush(bright ? kAccent : RGB(91, 148, 120));
  const HGDIOBJ old_brush = SelectObject(surface, dot);
  const HGDIOBJ old_pen = SelectObject(surface, GetStockObject(NULL_PEN));
  Ellipse(surface, Scaled(16, dpi_), Scaled(17, dpi_),
          Scaled(25, dpi_), Scaled(26, dpi_));
  SelectObject(surface, old_pen);
  SelectObject(surface, old_brush);
  DeleteObject(dot);

  const LONG right = region.right - Scaled(14, dpi_);
  const LONG left = Scaled(36, dpi_);
  DrawLabel(surface, L"Xpozio", {left, Scaled(10, dpi_), right, Scaled(30, dpi_)},
            Scaled(13, dpi_), FW_SEMIBOLD, kAccent);
  DrawLabel(surface, activity_, {left, Scaled(30, dpi_), right, Scaled(54, dpi_)},
            Scaled(15, dpi_), FW_MEDIUM, kText);
  EndPaint(window_, &work);
}

LRESULT CALLBACK ActivityOverlay::WindowProcedure(HWND window, UINT message,
                                                   WPARAM wparam, LPARAM lparam) {
  if (message == WM_NCCREATE) {
    const auto* create = reinterpret_cast<CREATESTRUCTW*>(lparam);
    SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(create->lpCreateParams));
  }
  auto* overlay = reinterpret_cast<ActivityOverlay*>(GetWindowLongPtrW(window, GWLP_USERDATA));
  switch (message) {
    case WM_NCHITTEST:
      return HTTRANSPARENT;
    case WM_MOUSEACTIVATE:
      return MA_NOACTIVATE;
    case WM_ERASEBKGND:
      return 1;
    case WM_PAINT:
      if (overlay && overlay->window_) {
        overlay->Paint();
        return 0;
      }
      break;
    case WM_TIMER:
      if (overlay && wparam == kPulse && !overlay->activity_.empty()) {
        ++overlay->pulse_;
        overlay->Place();
        InvalidateRect(window, nullptr, FALSE);
        return 0;
      }
      break;
  }
  return DefWindowProcW(window, message, wparam, lparam);
}
