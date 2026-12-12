@echo off
setlocal enabledelayedexpansion
chcp 65001 >nul 2>&1
set "PSModulePath=%USERPROFILE%\Documents\WindowsPowerShell\Modules;%ProgramFiles%\WindowsPowerShell\Modules;%SystemRoot%\System32\WindowsPowerShell\v1.0\Modules"
set "SELF_DELETE=0"
if exist "%~dp0scripts\Uninstall-Release.ps1" (
    set "UNINSTALL_PS=%~dp0scripts\Uninstall-Release.ps1"
) else (
    set "UNINSTALL_PS=%~dp0Uninstall-Release.ps1"
    set "SELF_DELETE=1"
)
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%UNINSTALL_PS%" %*
set "EC=!ERRORLEVEL!"
if "%~1"=="" pause
if "!SELF_DELETE!"=="1" if "!EC!"=="0" (
    (goto) 2>nul & del /f /q "%~f0" >nul 2>&1 & exit /b 0
)
exit /b !EC!
