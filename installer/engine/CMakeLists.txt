# SPDX-License-Identifier: GPL-2.0-or-later
# LumenStep's partition module for Calamares. Everything that touches a drive
# is Calamares' own partition module, compiled here from its unmodified
# sources without its pages. The only new code is Pilot.cpp, which answers
# questions about the drives and passes on the choices made in the LumenStep
# installer. Calamares loads it under the stock module's name, "partition",
# because other stock modules ask for that name.
cmake_minimum_required(VERSION 3.16)
project(lumenpilot CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_AUTOMOC ON)
set(CMAKE_AUTOUIC OFF)

set(CALAMARES_SOURCE "" CACHE PATH "Calamares source tree matching the installed Calamares")
set(partition "${CALAMARES_SOURCE}/src/modules/partition")
if(NOT EXISTS "${partition}/core/PartitionCoreModule.cpp")
    message(FATAL_ERROR "CALAMARES_SOURCE must point at the Calamares source tree")
endif()

find_package(Calamares REQUIRED)
find_package(Qt6 REQUIRED COMPONENTS Concurrent DBus Widgets)
find_package(KF6CoreAddons REQUIRED)
find_package(KF6I18n REQUIRED)
find_package(KF6WidgetsAddons REQUIRED)
find_package(KPMcore REQUIRED)

file(GLOB core "${partition}/core/*.cpp")
file(GLOB jobs "${partition}/jobs/*.cpp")

include_directories("${partition}" "${CALAMARES_SOURCE}" /usr/include/libcalamares)

# The same definition Calamares' own build gives its partition module.
math(EXPR kpmcore_version
    "(0x${KPMcore_VERSION_MAJOR} * 0x10000) + (0x${KPMcore_VERSION_MINOR} * 0x100) + 0x${KPMcore_VERSION_PATCH}"
    OUTPUT_FORMAT HEXADECIMAL)
add_compile_definitions(WITH_KPMcore=${kpmcore_version})

calamares_add_plugin(lumenpilot
    TYPE viewmodule
    EXPORT_MACRO PLUGINDLLEXPORT_PRO
    SOURCES
        Pilot.cpp
        "${partition}/Config.cpp"
        ${core}
        ${jobs}
    LINK_PRIVATE_LIBRARIES
        kpmcore
        Qt6::Concurrent
        Qt6::DBus
        KF6::CoreAddons
        KF6::I18n
        KF6::WidgetsAddons
    NO_CONFIG
    NO_INSTALL
    SHARED_LIB
)
