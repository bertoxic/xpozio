#include "desktop_target.h"

#include <shellapi.h>
#include <winrt/Windows.Foundation.h>
#include <winrt/Windows.Foundation.Collections.h>
#include <winrt/Windows.Graphics.Imaging.h>
#include <winrt/Windows.Media.Ocr.h>
#include <winrt/Windows.Storage.Streams.h>

#include <cstring>
#include <sstream>
#include <vector>

namespace {
struct Frame {
  int width = 0;
  int height = 0;
  std::vector<uint8_t> bitmap;
};

Frame CaptureClient(HWND window, RECT area) {
  const int w = area.right - area.left;
  const int h = area.bottom - area.top;
  if (w < 16 || h < 16 || w > 5000 || h > 3200) return {};
  const double scale = std::min({1.0, 1200.0 / w, 900.0 / h});
  Frame frame{std::max(1, static_cast<int>(w * scale)),
              std::max(1, static_cast<int>(h * scale)), {}};
  HDC screen = GetDC(nullptr);
  if (!screen) return {};
  HDC source = CreateCompatibleDC(screen);
  HDC target = CreateCompatibleDC(screen);
  HBITMAP full = CreateCompatibleBitmap(screen, w, h);
  BITMAPINFO info{};
  info.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
  info.bmiHeader.biWidth = frame.width;
  info.bmiHeader.biHeight = -frame.height;
  info.bmiHeader.biPlanes = 1;
  info.bmiHeader.biBitCount = 32;
  void* pixels = nullptr;
  HBITMAP scaled = CreateDIBSection(screen, &info, DIB_RGB_COLORS, &pixels, nullptr, 0);
  if (source && target && full && scaled) {
    const HGDIOBJ old_source = SelectObject(source, full);
    const HGDIOBJ old_target = SelectObject(target, scaled);
    PatBlt(source, 0, 0, w, h, BLACKNESS);
    SetStretchBltMode(target, HALFTONE);
    SetBrushOrgEx(target, 0, 0, nullptr);
    // The full-content flag also lets composition-backed windows draw their client.
    const bool painted = PrintWindow(window, source, PW_CLIENTONLY | 2) != FALSE;
    if (painted && StretchBlt(target, 0, 0, frame.width, frame.height,
                             source, 0, 0, w, h, SRCCOPY)) {
      GdiFlush();
      BITMAPFILEHEADER header{};
      header.bfType = 0x4d42;
      header.bfOffBits = sizeof(header) + sizeof(info.bmiHeader);
      const size_t bytes = static_cast<size_t>(frame.width) * frame.height * 4;
      header.bfSize = header.bfOffBits + static_cast<DWORD>(bytes);
      frame.bitmap.resize(header.bfSize);
      std::memcpy(frame.bitmap.data(), &header, sizeof(header));
      std::memcpy(frame.bitmap.data() + sizeof(header), &info.bmiHeader, sizeof(info.bmiHeader));
      std::memcpy(frame.bitmap.data() + header.bfOffBits, pixels, bytes);
    }
    SelectObject(source, old_source);
    SelectObject(target, old_target);
  }
  if (full) DeleteObject(full);
  if (scaled) DeleteObject(scaled);
  if (source) DeleteDC(source);
  if (target) DeleteDC(target);
  ReleaseDC(nullptr, screen);
  return frame;
}

bool Write(const void* data, size_t size) {
  DWORD written = 0;
  return WriteFile(GetStdHandle(STD_OUTPUT_HANDLE), data, static_cast<DWORD>(size),
                   &written, nullptr) && written == size;
}

std::string ReadText(const Frame& frame) {
  using namespace winrt::Windows::Graphics::Imaging;
  using namespace winrt::Windows::Media::Ocr;
  using namespace winrt::Windows::Storage::Streams;
  std::ostringstream output;
  try {
    const auto engine = OcrEngine::TryCreateFromUserProfileLanguages();
    if (!engine) return "unavailable\n";
    DataWriter bytes;
    constexpr size_t offset = sizeof(BITMAPFILEHEADER) + sizeof(BITMAPINFOHEADER);
    bytes.WriteBytes(winrt::array_view<const uint8_t>(
        frame.bitmap.data() + offset, frame.bitmap.data() + frame.bitmap.size()));
    const auto image = SoftwareBitmap::CreateCopyFromBuffer(
        bytes.DetachBuffer(), BitmapPixelFormat::Bgra8, frame.width, frame.height,
        BitmapAlphaMode::Ignore);
    const auto result = engine.RecognizeAsync(image).get();
    output << "ready\n";
    size_t count = 0;
    for (const auto& line : result.Lines()) {
      for (const auto& word : line.Words()) {
        if (++count > 160) return output.str();
        const auto box = word.BoundingRect();
        const std::wstring text(word.Text().c_str());
        if (text.empty() || text.size() > 120 ||
            text.find_first_of(L"\r\n\t") != std::wstring::npos) continue;
        output << static_cast<int>(box.X) << '\t'
               << static_cast<int>(box.Y) << '\t'
               << static_cast<int>(box.Width) << '\t'
               << static_cast<int>(box.Height) << '\t' << DesktopUtf8(text) << '\n';
      }
    }
    return output.str();
  } catch (const winrt::hresult_error&) {
    return "unavailable\n";
  }
}
}  // namespace

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
  int count = 0;
  LPWSTR* args = CommandLineToArgvW(GetCommandLineW(), &count);
  if (!args) return 2;
  wchar_t* tail = nullptr;
  const auto id = count == 2 ? wcstoull(args[1], &tail, 10) : 0;
  const bool valid = id && tail && !*tail;
  LocalFree(args);
  if (!valid) return 2;
  SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
  winrt::init_apartment(winrt::apartment_type::multi_threaded);
  const auto window = reinterpret_cast<HWND>(id);
  DesktopTarget target;
  if (!ReadDesktopTarget(window, target)) return 3;
  const auto frame = CaptureClient(window, target.area);
  if (frame.bitmap.empty()) return 4;
  const auto title = DesktopUtf8(target.title);
  std::ostringstream header;
  header << frame.bitmap.size() << ' ' << frame.width << ' ' << frame.height << ' '
         << target.process << ' ' << target.created << ' ' << target.area.left << ' '
         << target.area.top << ' ' << target.area.right << ' ' << target.area.bottom
         << ' ' << title.size() << '\n';
  const auto metadata = header.str();
  const auto text = ReadText(frame);
  const bool sent = Write(metadata.data(), metadata.size()) &&
                    Write(title.data(), title.size()) &&
                    Write(frame.bitmap.data(), frame.bitmap.size()) &&
                    Write(text.data(), text.size());
  return sent ? 0 : 5;
}
