#!/bin/sh
# run.sh <ci.sh arguments>: runs ci.sh in the CI's container, debian:trixie-slim (as the GitLab
# jobs did), with this job's environment and the plan's variables ($PLAN_VARS: base64 KEY=VALUE
# lines, ci.sh plan). EXTRA_PACKAGES adds Debian packages (the bootstrap's clang). ci.sh's exit
# status 3, a build warning, becomes a warning annotation on a job that passed.
set -u
# The disk free before and after the job, whose build trees stay. A runner starts with 85 GB free
# (x86-64) or 106 GB (arm64), far more than a job writes: LLVM's objects, the largest build, are
# 0.3 GB of ThinLTO bitcode. Deleting the preinstalled SDKs took 2 to 7 minutes per job.
df -h / | tail -1
env=$RUNNER_TEMP/ci.env
: >"$env"
for v in GITHUB_TOKEN GITHUB_ACTOR GITHUB_REPOSITORY GITHUB_REPOSITORY_OWNER GITHUB_SHA \
    GITHUB_REF_NAME GITHUB_RUN_ID GITHUB_RUN_NUMBER GITHUB_SERVER_URL GITHUB_API_URL \
    DEFAULT_BRANCH COMMIT_TITLE VOUCH VOUCH_MESSAGE NO_VOUCH FORCE PUBLISH SUITE_AUTH; do
  eval "x=\${$v-}"
  [ -z "$x" ] || printf '%s=%s\n' "$v" "$x" >>"$env"
done
if [ -n "${PLAN_VARS:-}" ]; then
  echo "$PLAN_VARS" | base64 -d | grep -v '=$' >>"$env" || :
fi
# CURL_HOME: .github/.curlrc, retries for every curl. The log goes to job.log too, for the errors.
{
docker run --rm -v "$PWD:/w" -w /w --env-file "$env" -e CURL_HOME=/w/.github \
  debian:trixie-slim sh -c '
  apt-get update -qq && apt-get install -y -qq --no-install-recommends ca-certificates curl \
    xz-utils bzip2 unzip patch m4 make perl cmake python3 meson ninja-build jq zstd \
    $1 >/dev/null &&
  cp .github/curl-gnu.sh /usr/local/bin/curl &&
  shift && exec ./ci.sh "$@"' sh "${EXTRA_PACKAGES:-}" "$@"
echo $? >"$RUNNER_TEMP/rc"
} 2>&1 | tee "$RUNNER_TEMP/job.log"
rc=$(cat "$RUNNER_TEMP/rc")
rm -f "$env"
# The container writes metrics to stdout, not to the cache or GitHub's host-only
# summary path. Keep the same data in the logs for CLI inspection.
case $1 in
  early|compress)
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
      sed -n 's/^package-metrics: //p' "$RUNNER_TEMP/job.log" >>"$GITHUB_STEP_SUMMARY"
    fi ;;
esac
# A failed job ends with its errors, each once, in the order of the log (make -k went on after
# the first): `gh run view --log-failed` shows them all. The first ten become annotations.
if [ $rc -ne 0 ] && [ $rc -ne 3 ]; then
  # cosmo's build (exited with, referenced unprivileged), compilers and linkers, make, tests
  grep -E 'error:|Error [0-9]+$|exited with [0-9]|referenced unprivileged|undefined (reference|symbol)|No rule to make target|^FAIL|: failed|Killed' \
    "$RUNNER_TEMP/job.log" | grep -v '(ignored)$' | awk '!seen[$0]++' | head -n 300 \
    >"$RUNNER_TEMP/errors"
  echo "== errors ($(wc -l <"$RUNNER_TEMP/errors"), first 300)"
  cat "$RUNNER_TEMP/errors"
  head -n 10 "$RUNNER_TEMP/errors" | sed 's/^/::error::/'
fi
df -h / | tail -1
if [ $rc -eq 3 ]; then
  echo "::warning::ci.sh $* passed with build warnings (above)"
  rc=0
fi
exit $rc
