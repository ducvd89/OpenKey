cmake_minimum_required(VERSION 3.12)
project(fcitx5-openkey VERSION 0.1.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF) # keeps gcc from defining the macro "linux"

include(GNUInstallDirs)

# The engine is shared with the macOS and Windows apps.
set(ENGINE_DIR "${CMAKE_CURRENT_SOURCE_DIR}/../../engine")
set(ENGINE_SOURCES
    ${ENGINE_DIR}/Engine.cpp
    ${ENGINE_DIR}/Vietnamese.cpp
    ${ENGINE_DIR}/Macro.cpp
    ${ENGINE_DIR}/SmartSwitchKey.cpp
    ${ENGINE_DIR}/ConvertTool.cpp)

# Check the bridge without fcitx: types key sequences and compares the text.
add_executable(bridge_test test/bridge_test.cpp src/bridge.cpp ${ENGINE_SOURCES})
target_compile_definitions(bridge_test PRIVATE LINUX)
target_include_directories(bridge_test PRIVATE src ${ENGINE_DIR} ${ENGINE_DIR}/platforms)
target_compile_options(bridge_test PRIVATE -w)
enable_testing()
add_test(NAME bridge COMMAND bridge_test)

option(BUILD_ADDON "Build the fcitx5 addon" ON)
if(BUILD_ADDON)
    find_package(Fcitx5Core REQUIRED)

    add_library(openkey MODULE src/openkey.cpp src/bridge.cpp ${ENGINE_SOURCES})
    target_compile_definitions(openkey PRIVATE LINUX)
    target_include_directories(openkey PRIVATE src ${ENGINE_DIR} ${ENGINE_DIR}/platforms)
    target_compile_options(openkey PRIVATE -w)
    target_compile_features(openkey PRIVATE cxx_std_20) # current fcitx5 headers need C++20
    target_link_libraries(openkey PRIVATE Fcitx5::Core)

    configure_file(data/openkey.conf openkey.conf @ONLY)
    install(TARGETS openkey DESTINATION "${CMAKE_INSTALL_LIBDIR}/fcitx5")
    install(FILES "${CMAKE_CURRENT_BINARY_DIR}/openkey.conf"
            DESTINATION "${CMAKE_INSTALL_DATADIR}/fcitx5/addon")
    install(FILES data/openkey-im.conf RENAME openkey.conf
            DESTINATION "${CMAKE_INSTALL_DATADIR}/fcitx5/inputmethod")
endif()
