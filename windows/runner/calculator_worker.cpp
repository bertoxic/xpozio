#include <windows.h>
#include <appmodel.h>
#include <shellapi.h>
#include <shobjidl.h>
#include <uiautomation.h>
#include <wrl/client.h>

#include <algorithm>
#include <cmath>
#include <cwchar>
#include <string>
#include <vector>

namespace {
using Microsoft::WRL::ComPtr;
constexpr wchar_t kPackage[] = L"Microsoft.WindowsCalculator_8wekyb3d8bbwe";
constexpr wchar_t kApplication[] = L"Microsoft.WindowsCalculator_8wekyb3d8bbwe!App";

int Reply(int code, const std::wstring& message) {
  if (message.empty()) return code;
  const int size = WideCharToMultiByte(CP_UTF8, 0, message.data(),
      static_cast<int>(message.size()), nullptr, 0, nullptr, nullptr);
  if (size <= 0) return code;
  std::string utf8(size, '\0');
  WideCharToMultiByte(CP_UTF8, 0, message.data(), static_cast<int>(message.size()),
      utf8.data(), size, nullptr, nullptr);
  DWORD written = 0;
  WriteFile(GetStdHandle(code == 0 ? STD_OUTPUT_HANDLE : STD_ERROR_HANDLE),
            utf8.data(), static_cast<DWORD>(utf8.size()), &written, nullptr);
  return code;
}

bool ParseOperand(const std::wstring& value, double* number) {
  if (value.empty() || value.size() > 11) return false;
  size_t digits = 0;
  bool decimal = false;
  for (size_t i = value[0] == L'-' ? 1 : 0; i < value.size(); ++i) {
    const wchar_t character = value[i];
    if (character >= L'0' && character <= L'9') {
      ++digits;
    } else if (character == L'.' && !decimal && digits > 0 && i + 1 < value.size()) {
      decimal = true;
    } else {
      return false;
    }
  }
  if (digits == 0 || digits > 9) return false;
  *number = std::wcstod(value.c_str(), nullptr);
  return std::isfinite(*number);
}

struct WindowSearch {
  DWORD process;
  std::vector<HWND> candidates;
};

BOOL CALLBACK MatchChild(HWND window, LPARAM pointer) {
  auto* match = reinterpret_cast<WindowSearch*>(pointer);
  DWORD process = 0;
  GetWindowThreadProcessId(window, &process);
  if (process != match->process) return TRUE;
  match->candidates.push_back(window);
  return FALSE;
}

BOOL CALLBACK MatchWindow(HWND window, LPARAM pointer) {
  if (!IsWindowVisible(window) || GetWindow(window, GW_OWNER)) return TRUE;
  if (MatchChild(window, pointer)) EnumChildWindows(window, MatchChild, pointer);
  return TRUE;
}

class Calculator {
 public:
  bool Connect(DWORD process) {
    process_ = process;
    if (FAILED(CoCreateInstance(CLSID_CUIAutomation8, nullptr, CLSCTX_INPROC_SERVER,
                                IID_PPV_ARGS(&automation_)))) return false;
    ComPtr<IUIAutomation2> settings;
    if (SUCCEEDED(automation_.As(&settings))) {
      settings->put_ConnectionTimeout(450);
      settings->put_TransactionTimeout(650);
    }
    for (int attempt = 0; attempt < 24; ++attempt) {
      WindowSearch search{process, {}};
      EnumWindows(MatchWindow, reinterpret_cast<LPARAM>(&search));
      for (HWND window : search.candidates) {
        root_.Reset();
        if (SUCCEEDED(automation_->ElementFromHandle(window, &root_)) &&
            Find(L"CalculatorResults")) return true;
      }
      Sleep(150);
    }
    return false;
  }

  bool Press(const wchar_t* id) const {
    const auto element = Find(id);
    BOOL enabled = FALSE;
    BOOL offscreen = TRUE;
    ComPtr<IUIAutomationInvokePattern> button;
    if (!element || FAILED(element->get_CurrentIsEnabled(&enabled)) || !enabled ||
        FAILED(element->get_CurrentIsOffscreen(&offscreen)) || offscreen ||
        FAILED(element->GetCurrentPatternAs(UIA_InvokePatternId, IID_PPV_ARGS(&button)))) {
      return false;
    }
    if (FAILED(button->Invoke())) return false;
    // The Calculator processes the Invoke event on its own UI thread.
    Sleep(45);
    return true;
  }

  bool Enter(const std::wstring& value) const {
    for (const wchar_t digit : value) {
      if (digit == L'-') continue;
      const wchar_t id[] = L"num0Button";
      std::wstring button(id);
      button[3] = digit;
      if (!Press(digit == L'.' ? L"decimalSeparatorButton" : button.c_str())) return false;
    }
    return value[0] != L'-' || Press(L"negateButton");
  }

  std::wstring VerifiedDisplay(double expected) const {
    for (int attempt = 0; attempt < 16; ++attempt) {
      const auto element = Find(L"CalculatorResults");
      BSTR label = nullptr;
      if (element && SUCCEEDED(element->get_CurrentName(&label)) && label) {
        const std::wstring display(label, SysStringLen(label));
        SysFreeString(label);
        const auto start = display.find_first_of(L"-\u22120123456789");
        if (start != std::wstring::npos) {
          auto numeric = display.substr(start);
          std::replace(numeric.begin(), numeric.end(), L'\u2212', L'-');
          double number = 0;
          if (SUCCEEDED(VarR8FromStr(numeric.c_str(), GetUserDefaultLCID(), 0, &number)) &&
              std::abs(number - expected) <= std::max(1e-12, std::abs(expected) * 1e-12)) {
            return numeric;
          }
        }
      }
      Sleep(75);
    }
    return {};
  }

 private:
  ComPtr<IUIAutomationElement> Find(const wchar_t* id) const {
    ComPtr<IUIAutomationCondition> id_condition, process_condition, condition;
    VARIANT name{};
    name.vt = VT_BSTR;
    name.bstrVal = SysAllocString(id);
    if (!name.bstrVal) return {};
    const HRESULT status = automation_->CreatePropertyCondition(
        UIA_AutomationIdPropertyId, name, &id_condition);
    VariantClear(&name);
    VARIANT process{};
    process.vt = VT_I4;
    process.lVal = static_cast<LONG>(process_);
    ComPtr<IUIAutomationElement> element;
    if (FAILED(status) || !root_ ||
        FAILED(automation_->CreatePropertyCondition(UIA_ProcessIdPropertyId, process, &process_condition)) ||
        FAILED(automation_->CreateAndCondition(id_condition.Get(), process_condition.Get(), &condition)) ||
        FAILED(root_->FindFirst(TreeScope_Descendants, condition.Get(), &element))) return {};
    return element;
  }

  DWORD process_ = 0;
  ComPtr<IUIAutomation> automation_;
  ComPtr<IUIAutomationElement> root_;
};

int Calculate(const std::wstring& left, const std::wstring& operation,
              const std::wstring& right) {
  double a = 0, b = 0, expected = 0;
  const wchar_t* action = nullptr;
  if (!ParseOperand(left, &a) || !ParseOperand(right, &b)) {
    return Reply(2, L"Calculator operands must have at most nine digits.");
  }
  if (operation == L"add") { action = L"plusButton"; expected = a + b; }
  if (operation == L"subtract") { action = L"minusButton"; expected = a - b; }
  if (operation == L"multiply") { action = L"multiplyButton"; expected = a * b; }
  if (operation == L"divide" && b != 0) { action = L"divideButton"; expected = a / b; }
  if (!action) return Reply(2, L"Choose add, subtract, multiply, or divide by a nonzero number.");

  ComPtr<IApplicationActivationManager> manager;
  if (FAILED(CoCreateInstance(CLSID_ApplicationActivationManager, nullptr,
                             CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&manager)))) {
    return Reply(3, L"Windows app activation is unavailable.");
  }
  CoAllowSetForegroundWindow(manager.Get(), nullptr);
  DWORD pid = 0;
  if (FAILED(manager->ActivateApplication(kApplication, nullptr, AO_NONE, &pid))) {
    return Reply(3, L"Microsoft Calculator could not be opened.");
  }
  HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, pid);
  if (!process) return Reply(3, L"Could not verify the Calculator process.");
  wchar_t family[PACKAGE_FAMILY_NAME_MAX_LENGTH + 1]{};
  UINT32 size = ARRAYSIZE(family);
  const bool trusted = GetPackageFamilyName(process, &size, family) == ERROR_SUCCESS &&
      std::wstring(family) == kPackage;
  if (!trusted) {
    CloseHandle(process);
    return Reply(3, L"Calculator package verification failed.");
  }
  Calculator calculator;
  const bool entered = calculator.Connect(pid) && calculator.Press(L"clearButton") &&
      calculator.Enter(left) && calculator.Press(action) && calculator.Enter(right) &&
      calculator.Press(L"equalButton");
  const auto result = entered ? calculator.VerifiedDisplay(expected) : std::wstring();
  CloseHandle(process);
  if (!entered) return Reply(4, L"Open Microsoft Calculator in Standard mode with its keypad visible.");
  if (result.empty()) return Reply(5, L"The displayed result could not be verified.");
  return Reply(0, result);
}
}  // namespace

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
  int argc = 0;
  LPWSTR* argv = CommandLineToArgvW(GetCommandLineW(), &argc);
  if (!argv) return 2;
  int result = 2;
  if (argc == 4) {
    HANDLE lock = CreateMutexW(nullptr, FALSE, L"Local\\XpozioCalculatorRun");
    if (!lock || WaitForSingleObject(lock, 0) > WAIT_ABANDONED) {
      result = Reply(4, L"Another Xpozio calculation is active.");
    } else {
      if (SUCCEEDED(CoInitializeEx(nullptr, COINIT_MULTITHREADED))) {
        result = Calculate(argv[1], argv[2], argv[3]);
        CoUninitialize();
      }
      ReleaseMutex(lock);
    }
    if (lock) CloseHandle(lock);
  }
  LocalFree(argv);
  return result;
}
