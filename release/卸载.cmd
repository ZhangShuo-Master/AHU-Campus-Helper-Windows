@echo off
setlocal
chcp 65001 >nul 2>&1
if exist "%~dp0scripts\Uninstall-Release.ps1" goto :from_package
if exist "%~dp0Uninstall-Release.ps1" goto :from_installed
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -Command "Write-Output '[ERROR_CODE: INCOMPLETE_RELEASE_PACKAGE] (ExitCode=11)'; Write-Output ([regex]::Unescape('\u672a\u627e\u5230\u5378\u8f7d\u811a\u672c Uninstall-Release.ps1\uff0c\u8bf7\u52ff\u76f4\u63a5\u5728\u672a\u89e3\u538b\u7684\u538b\u7f29\u5305\u9884\u89c8\u7a97\u53e3\u4e2d\u8fd0\u884c\uff01')); Write-Output ([regex]::Unescape('\u8bf7\u5728\u5df2\u5b89\u88c5\u76ee\u5f55\u3001Windows \u201c\u5df2\u5b89\u88c5\u7684\u5e94\u7528\u201d\u6216\u5f00\u59cb\u83dc\u5355\u201c\u5378\u8f7d AHU \u6821\u56ed\u7f51\u52a9\u624b\u201d\u4e2d\u6267\u884c\u5378\u8f7d\u3002'))"
if "%~1"=="" pause
exit /b 11

:from_package
set "UNINSTALL_PS=%~dp0scripts\Uninstall-Release.ps1"
set "SELF_DELETE=0"
if not "%~1"=="" goto :run_uninstall
if "%CAMPUS_UNINSTALL_FORCE_CLI%"=="1" goto :run_uninstall
if not exist "%~dp0scripts\CampusSetup.exe" goto :run_uninstall
if not exist "%~dp0payload\CampusInstall.psm1" goto :run_uninstall
set "PSModulePath=%USERPROFILE%\Documents\WindowsPowerShell\Modules;%ProgramFiles%\WindowsPowerShell\Modules;%SystemRoot%\System32\WindowsPowerShell\v1.0\Modules"
"%~dp0scripts\CampusSetup.exe" -Uninstall
exit /b %ERRORLEVEL%

:from_installed
set "UNINSTALL_PS=%~dp0Uninstall-Release.ps1"
set "SELF_DELETE=1"
set "CAMPUS_UNINSTALL_FROM_CMD=1"
set "CAMPUS_UNINSTALL_CMD_ROOT=%~dp0"
if not "%~1"=="" goto :run_uninstall
if "%CAMPUS_UNINSTALL_FORCE_CLI%"=="1" goto :run_uninstall
if not exist "%~dp0CampusSetup.exe" goto :run_uninstall
set "PSModulePath=%USERPROFILE%\Documents\WindowsPowerShell\Modules;%ProgramFiles%\WindowsPowerShell\Modules;%SystemRoot%\System32\WindowsPowerShell\v1.0\Modules"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "%UNINSTALL_PS%" -Wizard
set "EC=%ERRORLEVEL%"
if not "%EC%"=="0" exit /b %EC%
if exist "%UNINSTALL_PS%" exit /b 0
(goto) 2>nul & cd /d "%SystemRoot%\System32" & del /f /q "%~f0" >nul 2>&1 & rmdir "%~dp0" >nul 2>&1 & exit /b 0

:run_uninstall
set "PSModulePath=%USERPROFILE%\Documents\WindowsPowerShell\Modules;%ProgramFiles%\WindowsPowerShell\Modules;%SystemRoot%\System32\WindowsPowerShell\v1.0\Modules"
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%UNINSTALL_PS%" %*
set "EC=%ERRORLEVEL%"
if "%~1"=="" pause
if not "%SELF_DELETE%"=="1" exit /b %EC%
if not "%EC%"=="0" exit /b %EC%
if exist "%UNINSTALL_PS%" exit /b 0
(goto) 2>nul & cd /d "%SystemRoot%\System32" & del /f /q "%~f0" >nul 2>&1 & rmdir "%~dp0" >nul 2>&1 & exit /b 0
