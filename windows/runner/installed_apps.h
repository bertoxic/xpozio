#ifndef RUNNER_INSTALLED_APPS_H_
#define RUNNER_INSTALLED_APPS_H_

#include <string>

// Returns worker exit codes: 0 on success, 3 for a Shell error, and 4 if
// the requested catalog entry is missing or ambiguous.
int ListInstalledApps();
int OpenInstalledApp(const std::wstring& id, const std::wstring& label);

#endif  // RUNNER_INSTALLED_APPS_H_
