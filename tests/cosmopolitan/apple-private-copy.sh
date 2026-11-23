#!/bin/sh
# The earlier file-backed loader can fail after an in-place rewrite on Apple Silicon.
set -eu
[ "$#" -eq 2 ] || { echo "usage: $0 AARCH64_COMPILER LOADER" >&2; exit 2; }
cc=$1 loader=$2
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
export TMPDIR=$work

printf '#include <stdio.h>\nint main(void) { puts("first"); }\n' >"$work/first.c"
printf '#include <stdio.h>\nint main(void) { puts("second"); }\n' >"$work/second.c"
"$cc" "$work/first.c" -o "$work/probe.com"
"$cc" "$work/second.c" -o "$work/replacement.com"

[ "$("$loader" "$work/probe.com")" = first ]
identity=$(/usr/bin/stat -f '%d-%i' "$work/probe.com")
[ -f "$TMPDIR/.ape-1.11-copy-$identity" ]

exec 3<"$work/probe.com"
cat "$work/replacement.com" >"$work/probe.com"
[ "$("$loader" "$work/probe.com")" = second ]
