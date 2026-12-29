@echo off
setlocal
chcp 65001 >nul 2>&1
if exist "%~dp0scripts\Install-Release.ps1" goto :check_mode
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -Command "Write-Output '[ERROR_CODE: INCOMPLETE_RELEASE_PACKAGE] (ExitCode=11)'; Write-Output ([regex]::Unescape('\u672a\u627e\u5230\u5b89\u88c5\u811a\u672c scripts\\Install-Release.ps1\uff0c\u8bf7\u52ff\u76f4\u63a5\u5728\u538b\u7f29\u5305\u9884\u89c8\u7a97\u53e3\u4e2d\u53cc\u51fb\u8fd0\u884c\uff01')); Write-Output ([regex]::Unescape('\u8bf7\u8bbf\u95ee\u5b98\u65b9\u6700\u65b0\u53d1\u5e03\u9875\u4e0b\u8f7d\u6b63\u5f0f Windows \u79bb\u7ebf\u5b89\u88c5\u5305 AHU-Campus-Helper-Windows-v*.zip\uff08\u52ff\u4e0b Code -> Download ZIP \u6216 Source code\uff09\uff1a')); Write-Output '  https://github.com/ZhangShuo-Master/AHU-Campus-Helper-Windows/releases/latest'; Write-Output ([regex]::Unescape('\u5c06 ZIP \u5b8c\u6574\u89e3\u538b\u5230\u672c\u5730\u666e\u901a\u6587\u4ef6\u5939\u540e\u518d\u53cc\u51fb\u8fd0\u884c\u3002'))"
if "%~1"=="" pause
exit /b 11

:check_mode
if not "%~1"=="" goto :run_ps_install
if "%CAMPUS_SETUP_FORCE_CLI%"=="1" goto :run_ps_install
if not exist "%~dp0scripts\CampusSetup.exe" goto :run_ps_install
if not exist "%~dp0payload\CampusInstall.psm1" goto :run_ps_install
set "PSModulePath=%USERPROFILE%\Documents\WindowsPowerShell\Modules;%ProgramFiles%\WindowsPowerShell\Modules;%SystemRoot%\System32\WindowsPowerShell\v1.0\Modules"
"%~dp0scripts\CampusSetup.exe"
exit /b %ERRORLEVEL%

:run_ps_install
set "PSModulePath=%USERPROFILE%\Documents\WindowsPowerShell\Modules;%ProgramFiles%\WindowsPowerShell\Modules;%SystemRoot%\System32\WindowsPowerShell\v1.0\Modules"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\Install-Release.ps1" %*
set "EC=%ERRORLEVEL%"
if "%~1"=="" pause
exit /b %EC%
