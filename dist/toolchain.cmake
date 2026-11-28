# The cosmocc bundle's CMake toolchain: the bundle's clang for the host's CPU, and executables
# named *.exe, which the driver links as Actually Portable Executables. The bundle's CMake uses
# it for a new build directory that names no toolchain file, compiler or target system
# (patches/cmake/0005). Other CMakes can name it. It is a file, not in CMake's zip: CMake lists
# the toolchain file as an input of build.ninja, and Ninja cannot see another program's /zip.
# A project that sets CMAKE_SYSTEM_NAME before project(), as Zephyr does, keeps its own target.
if(DEFINED CMAKE_SYSTEM_NAME)
  return()
endif()
get_filename_component(cosmocc_bin "${CMAKE_CURRENT_LIST_DIR}/../../bin" ABSOLUTE)

# Cosmopolitan supports Windows on x86-64 only, also on Arm, where it runs emulated.
if(CMAKE_HOST_SYSTEM_NAME STREQUAL "Windows" OR
   CMAKE_HOST_SYSTEM_PROCESSOR MATCHES "^(x86_64|amd64|AMD64)$")
  set(CMAKE_SYSTEM_PROCESSOR x86_64)
else()
  set(CMAKE_SYSTEM_PROCESSOR aarch64)
endif()
# Elsewhere than Linux, the target system makes this a cross build, which runs no program that
# it builds. An APE starts by itself: env runs try_run's programs, tests and custom commands.
if(NOT CMAKE_HOST_SYSTEM_NAME STREQUAL "Linux")
  set(CMAKE_SYSTEM_NAME Linux)
  set(CMAKE_CROSSCOMPILING_EMULATOR "${cosmocc_bin}/../posix/bin/env")
endif()
# CMake finds the binary tools by the compilers' prefix.
set(CMAKE_C_COMPILER "${cosmocc_bin}/${CMAKE_SYSTEM_PROCESSOR}-unknown-cosmo-cc")
set(CMAKE_CXX_COMPILER "${cosmocc_bin}/${CMAKE_SYSTEM_PROCESSOR}-unknown-cosmo-c++")
# The platform files reset CMAKE_EXECUTABLE_SUFFIX after this file, but not these.
set(CMAKE_EXECUTABLE_SUFFIX_C .exe)
set(CMAKE_EXECUTABLE_SUFFIX_CXX .exe)
# FindPython3 takes the bundle's Python: a host Python cannot start an APE, which has no #! line
# for the kernel. A cache entry, so that -DPython3_EXECUTABLE= still chooses another.
set(Python3_EXECUTABLE "${cosmocc_bin}/python" CACHE FILEPATH "The Python interpreter")
