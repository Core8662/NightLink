$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$vendor = Join-Path $root "plugin\vendor\opus"
$opusLib = Join-Path $vendor "lib\opus.lib"
$opusHdr = Join-Path $vendor "include\opus\opus.h"

if ((Test-Path $opusLib) -and (Test-Path $opusHdr)) {
    Write-Host "[OK] Static libopus already built at $opusLib"
    exit 0
}

$srcRoot = Join-Path $root "plugin\vendor\opus_src"
$zipPath = Join-Path $root "plugin\vendor\opus-1.5.2.zip"
$buildDir = Join-Path $root "build\opus_build"

$cmake = (Get-Command cmake -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Source)
if (-not $cmake) {
    $candidates = @(
        "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe",
        "C:\Program Files\Microsoft Visual Studio\2022\Community\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe",
        "C:\Program Files\Microsoft Visual Studio\2022\Professional\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe",
        "C:\Program Files\Microsoft Visual Studio\2022\Enterprise\Common7\IDE\CommonExtensions\Microsoft\CMake\CMake\bin\cmake.exe",
        "C:\Program Files\CMake\bin\cmake.exe"
    )
    foreach ($c in $candidates) {
        if (Test-Path $c) { $cmake = $c; break }
    }
}
if (-not $cmake) {
    throw "Could not find cmake.exe. Install CMake or VS 2022 CMake tools."
}

New-Item -ItemType Directory -Path (Join-Path $root "plugin\vendor") -Force | Out-Null
if (-not (Test-Path $zipPath)) {
    Write-Host "[1/3] Downloading xiph/opus v1.5.2..."
    Invoke-WebRequest -Uri "https://github.com/xiph/opus/archive/refs/tags/v1.5.2.zip" -OutFile $zipPath -UseBasicParsing
}

if (-not (Test-Path (Join-Path $srcRoot "opus-1.5.2\CMakeLists.txt"))) {
    Write-Host "[2/3] Extracting opus v1.5.2..."
    if (Test-Path $srcRoot) { Remove-Item -Recurse -Force $srcRoot }
    Expand-Archive -Path $zipPath -DestinationPath $srcRoot -Force
}

$opusSrc = Join-Path $srcRoot "opus-1.5.2"
if (Test-Path $buildDir) { Remove-Item -Recurse -Force $buildDir }
New-Item -ItemType Directory -Path $buildDir -Force | Out-Null

Write-Host "[3/3] Configuring & building static libopus (Release, /MD)..."
$prevEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$hasCl = (Get-Command cl.exe -ErrorAction SilentlyContinue) -ne $null
$hasNmake = (Get-Command nmake.exe -ErrorAction SilentlyContinue) -ne $null
if ($hasCl -and $hasNmake) {
    & $cmake -S $opusSrc -B $buildDir -G "NMake Makefiles" `
        -DCMAKE_BUILD_TYPE=Release `
        -DBUILD_SHARED_LIBS=OFF `
        -DOPUS_BUILD_SHARED_LIBRARY=OFF `
        -DOPUS_BUILD_TESTING=OFF `
        -DOPUS_BUILD_PROGRAMS=OFF `
        -DOPUS_INSTALL_PKG_CONFIG_MODULE=OFF `
        -DOPUS_INSTALL_CMAKE_CONFIG_MODULE=OFF `
        -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreadedDLL
} else {
    & $cmake -S $opusSrc -B $buildDir -A x64 `
        -DBUILD_SHARED_LIBS=OFF `
        -DOPUS_BUILD_SHARED_LIBRARY=OFF `
        -DOPUS_BUILD_TESTING=OFF `
        -DOPUS_BUILD_PROGRAMS=OFF `
        -DOPUS_INSTALL_PKG_CONFIG_MODULE=OFF `
        -DOPUS_INSTALL_CMAKE_CONFIG_MODULE=OFF `
        -DCMAKE_MSVC_RUNTIME_LIBRARY=MultiThreadedDLL
}
$cfgExit = $LASTEXITCODE
if ($cfgExit -ne 0) { throw "CMake configure for libopus failed ($cfgExit)" }

& $cmake --build $buildDir --config Release --target opus --parallel
$bldExit = $LASTEXITCODE
$ErrorActionPreference = $prevEap
if ($bldExit -ne 0) { throw "CMake build for libopus failed ($bldExit)" }

$builtLib = Join-Path $buildDir "Release\opus.lib"
if (-not (Test-Path $builtLib)) {
    $builtLib = Get-ChildItem -Path $buildDir -Recurse -Filter "opus.lib" | Select-Object -First 1 -ExpandProperty FullName
}
if (-not $builtLib -or -not (Test-Path $builtLib)) {
    throw "Could not locate built opus.lib under $buildDir"
}

New-Item -ItemType Directory -Path (Join-Path $vendor "lib"), (Join-Path $vendor "include\opus") -Force | Out-Null
Copy-Item -Path $builtLib -Destination $opusLib -Force
Copy-Item -Path (Join-Path $opusSrc "include\*.h") -Destination (Join-Path $vendor "include\opus\") -Force

Write-Host "[OK] Static libopus v1.5.2 ready: $opusLib ($((Get-Item $opusLib).Length) bytes)"
