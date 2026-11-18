#!/bin/sh
# test-wine.sh <bundle> <workdir>: the Windows side of cosmocc-env.exe (hard links, the copy
# fallback, conflicts, relocation) and of activate.bat, under Wine on Linux x86-64. <bundle>
# is an uninstalled bundle (bin/cosmocc-env.exe and share/cosmocc/aliases); a reduced one with
# the manifest's lines for missing targets removed is enough. Set WINEPREFIX as needed.
# No pipes in the cosmo sh commands: under Wine 10 they can hang (see NOTES).
set -u
bundle=$(cd "$1" && pwd)
cd "$2" || exit
export WINEDEBUG=${WINEDEBUG:--all}
fails=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fails=$((fails + 1)); }
for mode in link copy; do
  d="$PWD/inst-$mode/My Tools"
  rm -rf "inst-$mode"
  mkdir -p "$d"
  cp -R "$bundle" "$d/cosmocc"
  r="$d/cosmocc"
  w=$(winepath -w "$r")
  opt=; [ $mode = copy ] && opt=--copy
  out=$(timeout 120 wine "$r/bin/cosmocc-env.exe" install $opt 2>&1); rc=$?
  [ $rc = 0 ] && ok "$mode: install ($(printf "%s\n" "$out" | tr '\r\n' '  '))" || { bad "$mode: install rc=$rc"; printf "%s\n" "$out"; }
  timeout 60 wine "$r/bin/cosmocc-env.exe" check >/dev/null 2>&1 && ok "$mode: check" || bad "$mode: check"
  n1=$(stat -c %h "$r/posix/bin/coreutils")
  echo "     $mode: coreutils link count $n1; ls.exe: $(stat -c '%h %s' "$r/posix/bin/ls.exe")"
  out=$(timeout 60 wine "$r/bin/cosmocc-env.exe" install $opt 2>&1) && ok "$mode: second install" || bad "$mode: second install: $out"
  # cmd: activate, run public commands by their .exe names, cosmo lookups by plain names
  cat >"$r/../t.bat" <<EOF
@echo off
set "PYTHONHOME=C:\\python home"
set "OLDPATH=%PATH%"
call "$w\\activate.bat"
echo PATH=%PATH%
echo TOOLCHAIN=%COSMOCC_TOOLCHAIN_PATH%
echo NOUSERSITE=%PYTHONNOUSERSITE% PYTHONHOME=[%PYTHONHOME%]
make --version >nul && echo cmd-make-ok
sh -c "make --version >/dev/null && ls --version >/dev/null && zcat --help >/dev/null && echo cosmo-names-ok"
call "$w\\activate.bat"
echo PATH2=%PATH%
call "$w\\activate.bat" deactivate
if "%PATH%"=="%OLDPATH%" (echo RESTORED) else (echo NOT-RESTORED %PATH%)
echo PYTHONHOME=[%PYTHONHOME%] TOOLCHAIN=[%COSMOCC_TOOLCHAIN_PATH%] SAVED=[%_COSMOCC_SAVED%]
call "$w\\activate.bat" --bogus
echo BOGUS=%ERRORLEVEL%
if "%PATH%"=="%OLDPATH%" (echo BOGUS-KEPT-PATH) else (echo BOGUS-CHANGED-PATH %PATH%)
call "$w\\activate.bat" --path=replace
echo REPLACED=%PATH%
rem Wine's for /f finds cmd.exe on PATH, which now has only the bundle
set "PATH=%OLDPATH%"
call "$w\\activate.bat" deactivate
call "$w\\activate.bat" --path replace
echo REPLACED2=%PATH%
EOF
  out=$(timeout 300 wine cmd /c "$(winepath -w "$r/../t.bat")" 2>&1 | tr -d '\r')
  printf "%s\n" "$out" | sed 's/^/     /'
  case $out in
    *cmd-make-ok*cosmo-names-ok*RESTORED*"PYTHONHOME=[C:\\python home] TOOLCHAIN=[] SAVED=[]"*) ok "$mode: cmd activation" ;;
    *) bad "$mode: cmd activation" ;;
  esac
  p1=$(printf "%s\n" "$out" | sed -n 's/^PATH=//p'); p2=$(printf "%s\n" "$out" | sed -n 's/^PATH2=//p')
  [ "$p1" = "$p2" ] && ok "$mode: repeated activation keeps PATH" || bad "$mode: repeated activation changed PATH"
  for v in REPLACED REPLACED2; do
    case $(printf "%s\n" "$out" | sed -n "s/^$v=//p") in
      "$w\\bin;$w\\posix\\bin") ok "$mode: --path=replace ($v)" ;;
      *) bad "$mode: --path=replace ($v)" ;;
    esac
  done
  case $out in
    *BOGUS=1*BOGUS-KEPT-PATH*) ok "$mode: a failed activation fails" ;;
    *) bad "$mode: a failed activation fails" ;;
  esac
  # relocation of the whole directory
  mv "$d" "$PWD/inst-$mode/Moved Tools"
  timeout 60 wine "$PWD/inst-$mode/Moved Tools/cosmocc/bin/cosmocc-env.exe" check >/dev/null 2>&1 &&
    ok "$mode: relocated check" || bad "$mode: relocated check"
done
# a conflict: an unrelated file at an alias location
r="$PWD/inst-link/Moved Tools/cosmocc"
rm -f "$r/posix/bin/cat"; echo unrelated >"$r/posix/bin/cat"
out=$(timeout 60 wine "$r/bin/cosmocc-env.exe" install 2>&1); rc=$?
[ $rc != 0 ] && [ "$(cat "$r/posix/bin/cat")" = unrelated ] && ok "conflict stops install: $(printf "%s\n" "$out" | head -1 | tr -d '\r')" || bad "conflict"
# git over HTTPS, the bundle's curl (NOTES.md, "git's curl on Windows"), if this bundle has git.
# Not seen to pass: under Wine through Rosetta on a Mac, git dies starting a thread, and cosmo's
# resolver finds no DNS server there.
r="$PWD/inst-link/Moved Tools/cosmocc"
out=$(timeout 20 wine "$r/bin/git" ls-remote https://github.com/git/git HEAD 2>&1)
case $out in
  *"	HEAD"*) ok "git ls-remote over https" ;;
  *) bad "git ls-remote over https: $(printf "%s\n" "$out" | tail -3 | tr -d '\r')" ;;
esac
echo "$fails failures"
