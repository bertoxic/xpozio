#ifndef RUNNER_ACTIVITY_OVERLAY_H_
#define RUNNER_ACTIVITY_OVERLAY_H_

#include <windows.h>

#include <string>

class ActivityOverlay {
 public:
  explicit ActivityOverlay(HWND owner);
  ~ActivityOverlay();
  bool SetActivity(std::wstring activity);

 private:
  static LRESULT CALLBACK WindowProcedure(HWND window, UINT message,
                                         WPARAM wparam, LPARAM lparam);
  bool Create();
  void Place();
  void Paint() const;

  HWND owner_;
  HWND window_ = nullptr;
  std::wstring activity_;
  UINT dpi_ = 96;
  unsigned pulse_ = 0;
};

#endif  // RUNNER_ACTIVITY_OVERLAY_H_
