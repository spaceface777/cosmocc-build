#!/bin/bash
# curl-gnu.sh: curl, which run.sh installs as /usr/local/bin/curl in the CI's container: a download
# from ftp.gnu.org tries GNU's mirrors first. ftp.gnu.org timed out from GitHub's amd64 runners
# (runs 46334227314 and 46394325055: four 134 s connect timeouts each). sources.txt's hashes check
# what any of them sends (lib.sh, src). Everything else is curl as it is.
real=/usr/bin/curl
args=("$@")
gnu=
for a in "${args[@]}"; do
  [[ $a == https://ftp.gnu.org/gnu/* ]] && gnu=1
done
[ -n "$gnu" ] || exec "$real" "$@"
for m in https://mirrors.kernel.org/gnu https://ftpmirror.gnu.org https://ftp.gnu.org/gnu; do
  try=("${args[@]/#https:\/\/ftp.gnu.org\/gnu/$m}")
  echo "curl-gnu.sh: $m" >&2
  "$real" --connect-timeout 30 "${try[@]}" && exit 0
done
exit 1
