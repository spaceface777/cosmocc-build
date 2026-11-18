@echo off
rem Use this cosmocc bundle in the current cmd window:
rem
rem   \path\to\cosmocc\activate.bat [--path=replace]
rem   \path\to\cosmocc\activate.bat deactivate
rem
rem By default the bundle's directories come before the host's PATH; --path=replace keeps
rem only the bundle's directories. "deactivate" restores the previous environment.
rem No parenthesized blocks: %~dp0 can contain ")", as in "Program Files (x86)".
rem for /f splits the arguments at "=", so the program also reads "--path replace". It also
rem hides the program's exit status: the program's last line sets _COSMOCC_ACTIVATED, and
rem without it, activation failed (the program printed why) and this script fails too.
if /i "%~1"=="deactivate" goto deactivate
set _COSMOCC_ACTIVATED=
for /f "usebackq delims=" %%L in (`"%~dp0bin\cosmocc-env.exe" activate cmd %*`) do %%L
if not defined _COSMOCC_ACTIVATED exit /b 1
set _COSMOCC_ACTIVATED=
goto :eof
:deactivate
for /f "usebackq delims=" %%L in (`"%~dp0bin\cosmocc-env.exe" deactivate cmd`) do %%L
