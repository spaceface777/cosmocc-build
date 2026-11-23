// Upstream headers omit the minimum values with Clang.
#include <stdint.h>
#include <wchar.h>

_Static_assert(WCHAR_MIN <= 0, "WCHAR_MIN must be defined");
_Static_assert(WINT_MIN <= 0, "WINT_MIN must be defined");
