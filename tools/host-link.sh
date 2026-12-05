#!/bin/sh
# CMake's native LLVM linker launcher. Probes run without a cache; actual links share
# one cache. Host lld 19 predates our fix for failed ThinLTO codegen (LLVM patch 0019).
# Serialize links (each backend already runs in parallel), and empty the cache if any
# link fails, so even a tolerated failure cannot poison the next link.
set -eu
[ -n "${HOST_THINLTO_CACHE:-}" ] || exec "$@"
cache=$HOST_THINLTO_CACHE
exec 9>"${HOST_THINLTO_LOCK:?}"
flock 9
if [ -f "$cache/.link-in-progress" ]; then
  rm -rf "$cache"
fi
mkdir -p "$cache"
: >"$cache/.link-in-progress"
if "$@" "-Wl,--thinlto-cache-dir=$cache" -Wl,--thinlto-cache-policy=cache_size_bytes=3g:cache_size=0%; then
  rm -f "$cache/.link-in-progress"
else
  status=$?
  rm -rf "$cache"
  exit "$status"
fi
