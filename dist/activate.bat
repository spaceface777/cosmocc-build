@echo off
rem Use this cosmocc bundle in the current cmd window:
rem
rem   \path\to\cosmocc\activate.bat [--path=replace]
rem   \path\to\cosmocc\activate.bat deactivate
rem
rem By default the bundle's directories come before the host's PATH; --path=replace keeps
rem only the bundle's directories. "deactivate" restores the previous environment.
rem No parenthesized blocks: %~dp0 can contain ")", as in "Program Files (x86)".
if /i "%~1"=="deactivate" goto deactivate
for /f "usebackq delims=" %%L in (`"%~dp0bin\cosmocc-env.exe" activate cmd %*`) do %%L
goto :eof
:deactivate
for /f "usebackq delims=" %%L in (`"%~dp0bin\cosmocc-env.exe" deactivate cmd`) do %%L
