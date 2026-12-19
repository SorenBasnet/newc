# newc top-level build. Builds newc.app (Swift/AppKit UI + ObjC++ bridge + CEF helpers).
# Configure/build via scripts/build_app.sh (out of tree, build/app).
cmake_minimum_required(VERSION 3.21)
project(newc LANGUAGES C CXX OBJCXX Swift)

if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE Release)
endif()
set(CMAKE_Swift_LANGUAGE_VERSION 5)

# --- CEF ---------------------------------------------------------------
if(NOT CEF_ROOT)
  set(CEF_ROOT "${CMAKE_CURRENT_SOURCE_DIR}/third_party/cef/current")
endif()
set(CMAKE_MODULE_PATH ${CMAKE_MODULE_PATH} "${CEF_ROOT}/cmake")
find_package(CEF REQUIRED)
add_subdirectory(${CEF_LIBCEF_DLL_WRAPPER_PATH} libcef_dll_wrapper)
PRINT_CEF_CONFIG()

set(NEWC_TARGET "newc")
set(NEWC_BUNDLE_ID "com.sorenbasnet.newc")
set(NEWC_VERSION "0.1.0")
set(VERSION_SHORT "${NEWC_VERSION}")
SET_CEF_TARGET_OUT_DIR()
set(NEWC_APP "${CEF_TARGET_OUT_DIR}/${NEWC_TARGET}.app")

# --- Bridge (ObjC++, the only place besides helper/ that includes CEF headers)
add_subdirectory(bridge)

# --- Helper apps (C++) ---------------------------------------------------
set(HELPER_SRCS helper/process_helper_mac.cc)

# --- Main app (Swift) ----------------------------------------------------
set(EXECUTABLE_NAME "${NEWC_TARGET}")
set(PRODUCT_NAME "${NEWC_TARGET}")
# AI Simplified View instruction layer: Swift sources + read-only contract resources
# (copied into Contents/Resources/SimplifiedViewContract by the newc_contract stamp target below).
set(NEWC_AI_CONTRACT_SWIFT app/AI/SimplifiedView/PageOutline.swift app/AI/SimplifiedView/LayoutPlan.swift
  app/AI/SimplifiedView/LayoutPlanValidator.swift app/AI/SimplifiedView/SimplifiedContract.swift
  app/AI/SimplifiedView/SimplifiedViewPlanner.swift)
set(NEWC_CONTRACT_DIR "${CMAKE_CURRENT_SOURCE_DIR}/app/AI/SimplifiedView/Contract")
file(GLOB_RECURSE NEWC_CONTRACT_FILES CONFIGURE_DEPENDS ${NEWC_CONTRACT_DIR}/*)
add_executable(${NEWC_TARGET} MACOSX_BUNDLE app/main.swift app/AppDelegate.swift app/BrowserWindowController.swift app/AddressBar.swift app/MainMenu.swift app/TabItem.swift app/CrashView.swift app/Theme.swift app/QuietTabRow.swift app/TabStripView.swift app/HistoryStore.swift app/HistoryWindowController.swift app/FindBar.swift app/Preferences.swift app/SettingsWindowController.swift app/DownloadManager.swift app/DownloadsWindowController.swift app/PermissionStore.swift app/PermissionPrompt.swift app/AI/AIProvider.swift app/AI/AIClient.swift app/AI/AnthropicClient.swift app/AI/OpenAICompatibleClient.swift app/AI/AICredentialStore.swift app/AI/AIProviderStore.swift app/AI/AIService.swift app/AI/OAuthSignIn.swift app/AI/AISettingsPane.swift app/AI/AIModelMenuButton.swift app/AI/AIMeaningPopover.swift ${NEWC_AI_CONTRACT_SWIFT})
# Not SET_EXECUTABLE_TARGET_PROPERTIES: CEF's C++ compiler flags are not valid for swiftc.
target_compile_options(${NEWC_TARGET} PRIVATE
  "SHELL:-import-objc-header ${CMAKE_CURRENT_SOURCE_DIR}/bridge/newc-Bridging-Header.h")
target_link_libraries(${NEWC_TARGET} PRIVATE newc_bridge ${CEF_STANDARD_LIBS})
# CMake adds -lc++ for the C++ deps and swiftc adds it too; silence the harmless duplicate.
target_link_options(${NEWC_TARGET} PRIVATE LINKER:-no_warn_duplicate_libraries)
add_dependencies(${NEWC_TARGET} libcef_dll_wrapper)
set_target_properties(${NEWC_TARGET} PROPERTIES
  MACOSX_BUNDLE_INFO_PLIST ${CMAKE_CURRENT_SOURCE_DIR}/app/mac/Info.plist.in
  RUNTIME_OUTPUT_DIRECTORY ${CEF_TARGET_OUT_DIR}
  )

# Copying the framework over an existing copy nests its symlinks (Versions/A/A ...), which
# breaks code signing; remove the old copy first.
add_custom_command(TARGET ${NEWC_TARGET} POST_BUILD
  COMMAND ${CMAKE_COMMAND} -E rm -rf "${NEWC_APP}/Contents/Frameworks/Chromium Embedded Framework.framework"
  VERBATIM)
COPY_MAC_FRAMEWORK("${NEWC_TARGET}" "${CEF_BINARY_DIR}" "${NEWC_APP}")

set(_helper_stamps)
# The helper plists are generated at configure time: re-configure when the template changes.
set_property(DIRECTORY APPEND PROPERTY CMAKE_CONFIGURE_DEPENDS "${CMAKE_CURRENT_SOURCE_DIR}/app/mac/helper-Info.plist.in")
foreach(_suffix_list ${CEF_HELPER_APP_SUFFIXES})
  string(REPLACE ":" ";" _suffix_list ${_suffix_list})
  list(GET _suffix_list 0 _name_suffix)
  list(GET _suffix_list 1 _target_suffix)
  list(GET _suffix_list 2 _plist_suffix)

  set(_helper_target "newc_Helper${_target_suffix}")
  set(_helper_output_name "newc Helper${_name_suffix}")

  # Per-helper Info.plist (configure_file would use shared variables).
  set(_helper_info_plist "${CMAKE_CURRENT_BINARY_DIR}/helper-Info${_target_suffix}.plist")
  file(READ "${CMAKE_CURRENT_SOURCE_DIR}/app/mac/helper-Info.plist.in" _plist_contents)
  string(REPLACE "\${EXECUTABLE_NAME}" "${_helper_output_name}" _plist_contents "${_plist_contents}")
  string(REPLACE "\${PRODUCT_NAME}" "${_helper_output_name}" _plist_contents "${_plist_contents}")
  string(REPLACE "\${BUNDLE_ID}" "${NEWC_BUNDLE_ID}" _plist_contents "${_plist_contents}")
  string(REPLACE "\${BUNDLE_ID_SUFFIX}" "${_plist_suffix}" _plist_contents "${_plist_contents}")
  string(REPLACE "\${VERSION_SHORT}" "${VERSION_SHORT}" _plist_contents "${_plist_contents}")
  file(WRITE ${_helper_info_plist} "${_plist_contents}")

  add_executable(${_helper_target} MACOSX_BUNDLE ${HELPER_SRCS})
  SET_EXECUTABLE_TARGET_PROPERTIES(${_helper_target})
  add_dependencies(${_helper_target} libcef_dll_wrapper)
  target_link_libraries(${_helper_target} libcef_dll_wrapper ${CEF_STANDARD_LIBS})
  set_target_properties(${_helper_target} PROPERTIES
    MACOSX_BUNDLE_INFO_PLIST ${_helper_info_plist}
    OUTPUT_NAME ${_helper_output_name}
    RUNTIME_OUTPUT_DIRECTORY ${CEF_TARGET_OUT_DIR}
    )

  # Copy each helper into the bundle via a real file-level dependency so ninja re-copies
  # whenever the helper binary is rebuilt.
  set(_helper_stamp "${CMAKE_CURRENT_BINARY_DIR}/${_helper_target}.bundled.stamp")
  add_custom_command(OUTPUT ${_helper_stamp}
    COMMAND ${CMAKE_COMMAND} -E copy_directory
            "${CEF_TARGET_OUT_DIR}/${_helper_output_name}.app"
            "${NEWC_APP}/Contents/Frameworks/${_helper_output_name}.app"
    COMMAND ${CMAKE_COMMAND} -E touch ${_helper_stamp}
    DEPENDS ${_helper_target} ${_helper_info_plist}
    VERBATIM)
  list(APPEND _helper_stamps ${_helper_stamp})
endforeach()
add_custom_target(newc_helpers DEPENDS ${_helper_stamps})
add_dependencies(${NEWC_TARGET} newc_helpers)
# The AI contract resources (read-only text files; version checked by SimplifiedContract.load).
# Stamp + custom target (like the helper stamps): editing a contract file re-copies it without a relink.
set(_contract_stamp "${CMAKE_CURRENT_BINARY_DIR}/contract.bundled.stamp")
add_custom_command(OUTPUT ${_contract_stamp}
  COMMAND ${CMAKE_COMMAND} -E rm -rf "${NEWC_APP}/Contents/Resources/SimplifiedViewContract"
  COMMAND ${CMAKE_COMMAND} -E copy_directory "${NEWC_CONTRACT_DIR}" "${NEWC_APP}/Contents/Resources/SimplifiedViewContract"
  COMMAND ${CMAKE_COMMAND} -E touch ${_contract_stamp}
  DEPENDS ${NEWC_CONTRACT_FILES}
  VERBATIM)
add_custom_target(newc_contract DEPENDS ${_contract_stamp})
add_dependencies(${NEWC_TARGET} newc_contract)
# swiftc leaves a dependency file next to the binary; it would break codesigning.
add_custom_command(TARGET ${NEWC_TARGET} POST_BUILD
  COMMAND ${CMAKE_COMMAND} -E rm -f "${NEWC_APP}/Contents/MacOS/${NEWC_TARGET}.d"
  VERBATIM)
