@echo off
if exist "%~dp0NightLink_Installer.exe" (
    start "" "%~dp0NightLink_Installer.exe"
) else (
    python "%~dp0nightlink_launcher.py"
)
