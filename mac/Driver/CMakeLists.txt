cmake_minimum_required(VERSION 3.20)
project(SuperAirAudioDriver CXX)

# The glasses as a sound device on the Mac: "SuperAir Glasses" to play to and "SuperAir Glasses
# Mic" to record from. Built by scripts/bundle.sh into SuperAir.app, which installs it.
set(CMAKE_CXX_STANDARD 17)
set(CMAKE_POSITION_INDEPENDENT_CODE ON)
set(CMAKE_BUILD_TYPE Release CACHE STRING "" FORCE)
set(CMAKE_OSX_ARCHITECTURES "arm64;x86_64" CACHE STRING "" FORCE)

add_subdirectory(vendor/libASPL)

add_library(SuperAirAudio MODULE Driver.cpp)
target_link_libraries(SuperAirAudio PRIVATE libASPL)
target_include_directories(SuperAirAudio PRIVATE vendor/libASPL/include)

set_target_properties(SuperAirAudio PROPERTIES
    OUTPUT_NAME "SuperAirAudio"
    BUNDLE true
    BUNDLE_EXTENSION "driver"
    PREFIX ""
    SUFFIX ""
    MACOSX_BUNDLE ON
    MACOSX_BUNDLE_INFO_PLIST "${CMAKE_CURRENT_SOURCE_DIR}/Info.plist.in"
    MACOSX_BUNDLE_BUNDLE_NAME "SuperAirAudio"
    MACOSX_BUNDLE_BUNDLE_VERSION "1.0.0"
    MACOSX_BUNDLE_GUI_IDENTIFIER "dev.superair.audio.driver"
    MACOSX_BUNDLE_SHORT_VERSION_STRING "1.0.0"
)
