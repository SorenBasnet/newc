# Objective-C++ bridge: the only layer (with helper/) that includes CEF headers.
# Public headers (BREngine.h, BRApplication.h, BRTab.h) must stay pure Objective-C
# so Swift can import them through newc-Bridging-Header.h. BRInternal.h is bridge-only.
add_library(newc_bridge STATIC
  BRVersion.h
  BRVersion.mm
  BRInternal.h
  BRScanRules.h
  BREngine.mm
  BRApplication.mm
  BRTab.mm
  BRDownloads.mm
  BRClientHandlers.h
  )
SET_LIBRARY_TARGET_PROPERTIES(newc_bridge)
target_include_directories(newc_bridge PUBLIC ${CMAKE_CURRENT_SOURCE_DIR})
target_include_directories(newc_bridge PRIVATE ${CEF_ROOT})  # for "include/cef_*.h"
target_compile_options(newc_bridge PRIVATE -fobjc-arc -std=c++20)  # CEF headers need C++20 (CMake does not apply CEF_CXX_COMPILER_FLAGS to OBJCXX)
add_dependencies(newc_bridge libcef_dll_wrapper)
target_link_libraries(newc_bridge PUBLIC libcef_dll_wrapper)
