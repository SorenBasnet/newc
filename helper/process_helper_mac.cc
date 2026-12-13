// Sub-process (helper) entry point. Modelled on cefsimple's process_helper_mac.cc.
#include "include/cef_app.h"
#include "include/wrapper/cef_library_loader.h"

// CEF_USE_SANDBOX is defined automatically by CEF's CMake config; pass
// -DUSE_SANDBOX=OFF to disable.
#if defined(CEF_USE_SANDBOX)
#include "include/cef_sandbox_mac.h"
#endif

int main(int argc, char* argv[]) {
#if defined(CEF_USE_SANDBOX)
  // Initialize the macOS sandbox for this helper process.
  CefScopedSandboxContext sandbox_context;
  if (!sandbox_context.Initialize(argc, argv)) {
    return 1;
  }
#endif

  // Load the CEF framework at runtime (required by the macOS sandbox).
  CefScopedLibraryLoader library_loader;
  if (!library_loader.LoadInHelper()) {
    return 1;
  }

  CefMainArgs main_args(argc, argv);
  return CefExecuteProcess(main_args, nullptr, nullptr);
}
