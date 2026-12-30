#ifndef RUNNER_DESKTOP_INPUT_H_
#define RUNNER_DESKTOP_INPUT_H_

#include <windows.h>
#include <flutter/encodable_value.h>

#include <string>

HWND AuthorizedDesktopWindow(const flutter::EncodableMap& args);
std::string PerformDesktopInput(HWND window, const flutter::EncodableMap& args);

#endif  // RUNNER_DESKTOP_INPUT_H_
