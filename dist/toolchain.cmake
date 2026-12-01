# The cosmocc bundle's CMake toolchain: the bundle's compiler for the host's CPU (GCC, or clang
# in the clang flavor: <arch>-unknown-cosmo-cc), and executables named *.exe, which the driver
# links as Actually Portable Executables. The bundle's CMake uses
# it for a new build directory that names no toolchain file, compiler or target system
# (patches/cmake/0005). Other CMakes can name it. It is a file, not in CMake's zip: CMake lists
# the toolchain file as an input of build.ninja, and Ninja cannot see another program's /zip.
# A project that sets CMAKE_SYSTEM_NAME before project(), as Zephyr does, keeps its own target.
if(DEFINED CMAKE_SYSTEM_NAME)
  return()
endif()
get_filename_component(cosmocc_bin "${CMAKE_CURRENT_LIST_DIR}/../../bin" ABSOLUTE)

# The host's CPU, Windows on ARM64's too, which runs AArch64 programs natively: the bundle's
# CMake says aarch64 there (Cosmopolitan's uname()), and Windows' own CMake ARM64.
if(CMAKE_HOST_SYSTEM_PROCESSOR MATCHES "^(x86_64|amd64|AMD64)$")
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
# find_package, find_library and find_path: $COSMOS first, then the bundle's libraries for the
# target CPU (zlib, OpenSSL, ...), before the host's prefixes, whose headers are for its own C
# library. (The platform files append the host's to these.)
list(PREPEND CMAKE_SYSTEM_PREFIX_PATH "${cosmocc_bin}/../${CMAKE_SYSTEM_PROCESSOR}-linux-cosmo")
if(NOT "$ENV{COSMOS}" STREQUAL "")
  list(PREPEND CMAKE_SYSTEM_PREFIX_PATH "$ENV{COSMOS}")
endif()
# The platform files reset CMAKE_EXECUTABLE_SUFFIX after this file, but not these.
set(CMAKE_EXECUTABLE_SUFFIX_C .exe)
set(CMAKE_EXECUTABLE_SUFFIX_CXX .exe)
# FindPython3 takes the bundle's Python: a host Python cannot start an APE, which has no #! line
# for the kernel. A cache entry, so that -DPython3_EXECUTABLE= still chooses another.
set(Python3_EXECUTABLE "${cosmocc_bin}/python" CACHE FILEPATH "The Python interpreter")
