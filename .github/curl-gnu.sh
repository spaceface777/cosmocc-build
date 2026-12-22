#!/bin/bash
# curl-gnu.sh: curl, which run.sh installs as /usr/local/bin/curl in the CI's container: a download
# of GNU's (ftpmirror.gnu.org in sources.txt, or ftp.gnu.org) tries more than one server.
# ftpmirror.gnu.org redirects to a nearby mirror, the same one on each retry, and one whose
# certificate curl refused failed two jobs (run 51044472904). ftp.gnu.org timed out from GitHub's
# amd64 runners (runs 46334227314 and 46394325055: four 134 s connect timeouts each).
# sources.txt's hashes check what any of them sends (lib.sh, src). Everything else is curl as it is.
real=/usr/bin/curl
gnu='^https://(ftpmirror|ftp)\.gnu\.org/gnu/'
found=
for a in "$@"; do
  [[ $a =~ $gnu ]] && found=1
done
[ -n "$found" ] || exec "$real" "$@"
for m in https://mirrors.kernel.org/gnu https://ftpmirror.gnu.org/gnu https://ftp.gnu.org/gnu; do
  try=()
  for a in "$@"; do
    [[ $a =~ $gnu ]] && a=$m/${a#https://*/gnu/}
    try+=("$a")
  done
  echo "curl-gnu.sh: $m" >&2
  "$real" --connect-timeout 30 "${try[@]}" && exit 0
done
exit 1
