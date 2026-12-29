@echo off
setlocal
set "PSModulePath=%USERPROFILE%\Documents\WindowsPowerShell\Modules;%ProgramFiles%\WindowsPowerShell\Modules;%SystemRoot%\System32\WindowsPowerShell\v1.0\Modules"
start "" "%~dp0Tray\CampusTray.exe" %*
exit /b 0
