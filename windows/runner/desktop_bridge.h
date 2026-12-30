#ifndef RUNNER_DESKTOP_BRIDGE_H_
#define RUNNER_DESKTOP_BRIDGE_H_

#include <flutter/binary_messenger.h>
#include <windows.h>

void RegisterDesktopBridge(flutter::BinaryMessenger* messenger, HWND owner);

#endif  // RUNNER_DESKTOP_BRIDGE_H_
