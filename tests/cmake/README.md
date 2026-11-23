# CMake

| Patch | Check |
|---|---|
| 0001 | Build CMake on Cosmopolitan and run `cmake -P child.cmake`. libuv must build with the POSIX backend and start a child. |
| 0002 | Run `sh drive-paths.sh WORK CMAKE NINJA CC AR` on Windows. The two spellings of an input must resolve to one file. Use `SCRIPT_ONLY=1` under Wine. |
| 0003 | Run `cmake -P child.cmake` under Wine. The call must return its output and exit status. |
| 0004 | Build with `CMake_MULTICALL=ON`. Run `cmake --version`, `ctest --version`, and `cpack --version` through the installed aliases. Each must identify its own tool. |
