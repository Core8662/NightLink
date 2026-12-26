@echo off
setlocal
set "DIR=%~dp0"
if exist "%DIR%NightLink_Installer.exe" (
    start "" "%DIR%NightLink_Installer.exe"
    exit /b 0
)
where python >nul 2>&1
if not errorlevel 1 (
    python "%DIR%nightlink_launcher.py"
    if errorlevel 1 pause
    exit /b %errorlevel%
)
where py >nul 2>&1
if not errorlevel 1 (
    py -3 "%DIR%nightlink_launcher.py"
    if errorlevel 1 pause
    exit /b %errorlevel%
)
echo [ERROR] Could not find NightLink_Installer.exe or Python 3.
echo Download NightLink_Installer.exe from:
echo   https://github.com/Core8662/NightLink/releases/latest
pause
exit /b 1
