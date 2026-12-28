@echo off
setlocal enabledelayedexpansion

set "ROOT=%~dp0.."
for %%I in ("%ROOT%") do set "ROOT=%%~fI"

set "VCVARS=C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat"
if not exist "%VCVARS%" (
    echo [ERROR] Could not find vcvars64.bat at "%VCVARS%"
    exit /b 1
)

call "%VCVARS%" >nul
if errorlevel 1 (
    echo [ERROR] vcvars64.bat failed
    exit /b 1
)

set "BUILD_DIR=%ROOT%\build"
set "OUT_DLL=%ROOT%\mod\red4ext\plugins\NightLink\NightLink.dll"
set "OUT_TEST=%BUILD_DIR%\nightlink_net_test.exe"
set "SDK_INC=%ROOT%\plugin\vendor\RED4ext.SDK\include"
set "OPUS_INC=%ROOT%\plugin\vendor\opus\include"
set "OPUS_LIB=%ROOT%\plugin\vendor\opus\lib\opus.lib"
set "MONOCYPHER_C=%ROOT%\plugin\src\crypto\monocypher.c"
set "MONOCYPHER_OBJ=%BUILD_DIR%\monocypher.obj"

if not exist "%BUILD_DIR%" mkdir "%BUILD_DIR%"
if not exist "%BUILD_DIR%\test" mkdir "%BUILD_DIR%\test"
if not exist "%ROOT%\mod\red4ext\plugins\NightLink" mkdir "%ROOT%\mod\red4ext\plugins\NightLink"

echo [1/4] Ensuring static libopus v1.5.2...
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%ROOT%\scripts\build_opus.ps1"
if errorlevel 1 (
    echo [ERROR] Failed to prepare static libopus
    exit /b 1
)

echo [2/4] Compiling Monocypher 4.0.3 (C) and NightLink.dll (C++20)...
cl.exe /nologo /TC /O2 /MD /W3 /c ^
    /D_CRT_SECURE_NO_WARNINGS ^
    "%MONOCYPHER_C%" ^
    /Fo"%MONOCYPHER_OBJ%"
if errorlevel 1 (
    echo [ERROR] Failed to compile monocypher.c
    exit /b 1
)

cl.exe /nologo /std:c++20 /O2 /EHsc /MD /W3 /LD ^
    /DWIN32_LEAN_AND_MEAN /DNOMINMAX /D_CRT_SECURE_NO_WARNINGS ^
    /I"%SDK_INC%" /I"%OPUS_INC%" /I"%ROOT%\plugin\src" ^
    "%ROOT%\plugin\src\Main.cpp" "%ROOT%\plugin\src\NetCore.cpp" "%ROOT%\plugin\src\VoiceEngine.cpp" "%MONOCYPHER_OBJ%" ^
    /Fo"%BUILD_DIR%\\" ^
    /Fe"%OUT_DLL%" ^
    /link /IMPLIB:"%BUILD_DIR%\NightLink.lib" "%OPUS_LIB%" ws2_32.lib user32.lib winmm.lib bcrypt.lib
if errorlevel 1 (
    echo [ERROR] Failed to compile NightLink.dll
    exit /b 1
)

echo [3/4] Compiling nightlink_net_test.exe...
cl.exe /nologo /std:c++20 /O2 /EHsc /MD /W3 ^
    /DWIN32_LEAN_AND_MEAN /DNOMINMAX /D_CRT_SECURE_NO_WARNINGS ^
    /I"%OPUS_INC%" /I"%ROOT%\plugin\src" ^
    "%ROOT%\plugin\test\net_test.cpp" "%ROOT%\plugin\src\NetCore.cpp" "%ROOT%\plugin\src\VoiceEngine.cpp" "%MONOCYPHER_OBJ%" ^
    /Fo"%BUILD_DIR%\test\\" ^
    /Fe"%OUT_TEST%" ^
    /link "%OPUS_LIB%" ws2_32.lib winmm.lib bcrypt.lib
if errorlevel 1 (
    echo [ERROR] Failed to compile nightlink_net_test.exe
    exit /b 1
)

echo [4/4] Running loopback network + crypto + rewind + Opus test suite...
"%OUT_TEST%"
if errorlevel 1 (
    echo [ERROR] Loopback test failed
    exit /b 1
)

echo [OK] Build and tests succeeded!
echo   DLL:  %OUT_DLL%
echo   Test: %OUT_TEST%
exit /b 0
