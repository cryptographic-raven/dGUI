@echo off
REM dGUI build script (standalone MIT-licensed Slate-like UI library, zero engine dependencies)
REM   build.bat check  -> type-check dgui for Windows AND Linux
REM   build.bat test   -> run dgui unit tests (tests\)

setlocal
set "ROOT=%~dp0"
set FLAGS=-collection:dgui="%ROOT%." -vet -strict-style
if not exist "%ROOT%bin" mkdir "%ROOT%bin"

if "%1"=="check" goto :check
if "%1"=="test"  goto :test
echo usage: build.bat check ^| test
exit /b 1

:check
for %%T in (windows_amd64 linux_amd64) do (
	odin check "%ROOT%dgui" %FLAGS% -no-entry-point -target:%%T || exit /b 1
)
echo OK
exit /b 0

:test
odin test "%ROOT%tests" %FLAGS% -out:"%ROOT%bin\dgui_tests.exe" || exit /b 1
exit /b 0
