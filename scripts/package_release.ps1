$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $PSScriptRoot
$distDir = Join-Path $root "dist"
$stageDir = Join-Path $distDir "stage_NightLink_v1.2.0"
$zipPath = Join-Path $distDir "NightLink-v1.2.0-CP2077-2.51.zip"

Write-Host "=== [1/4] Building NightLink.dll & nightlink_net_test.exe ==="
cmd.exe /c (Join-Path $root "scripts\build.bat")
if ($LASTEXITCODE -ne 0) { throw "C++ build / direct tests failed (exit $LASTEXITCODE)" }

Write-Host "=== [2/4] Testing & Building Rust nightlink_relay.exe (v1.2.0) ==="
Push-Location (Join-Path $root "relay")
try {
    cargo test
    if ($LASTEXITCODE -ne 0) { throw "Rust relay unit tests failed (exit $LASTEXITCODE)" }
    cargo build --release
    if ($LASTEXITCODE -ne 0) { throw "Rust relay build failed (exit $LASTEXITCODE)" }
    Copy-Item "target\release\nightlink_relay.exe" "nightlink_relay.exe" -Force
} finally {
    Pop-Location
}

Write-Host "=== [3/4] Running live Relay integration test (14/14) ==="
$relayExe = Join-Path $root "relay\nightlink_relay.exe"
$testExe = Join-Path $root "build\nightlink_net_test.exe"
$proc = Start-Process -FilePath $relayExe -ArgumentList "--port","27299" -PassThru -WindowStyle Hidden
Start-Sleep -Milliseconds 350
try {
    & $testExe --relay 27299
    if ($LASTEXITCODE -ne 0) { throw "Live relay tests failed (exit $LASTEXITCODE)" }
} finally {
    if ($proc -and -not $proc.HasExited) {
        Stop-Process -Id $proc.Id -Force
    }
}

Write-Host "=== [4/4] Packaging release zip ==="
if (Test-Path $stageDir) { Remove-Item -Recurse -Force $stageDir }
if (Test-Path $zipPath) { Remove-Item -Force $zipPath }
New-Item -ItemType Directory -Path $stageDir -Force | Out-Null

Copy-Item -Recurse (Join-Path $root "mod") (Join-Path $stageDir "mod")
Copy-Item -Recurse (Join-Path $root "launcher") (Join-Path $stageDir "launcher")
New-Item -ItemType Directory -Path (Join-Path $stageDir "relay") -Force | Out-Null
Copy-Item $relayExe (Join-Path $stageDir "relay\nightlink_relay.exe")
New-Item -ItemType Directory -Path (Join-Path $stageDir "docs") -Force | Out-Null
Copy-Item (Join-Path $root "docs\ROADMAP.md") (Join-Path $stageDir "docs\ROADMAP.md")
Copy-Item (Join-Path $root "README.md") (Join-Path $stageDir "README.md")
Copy-Item (Join-Path $root "LICENSE") (Join-Path $stageDir "LICENSE")

# Remove any transient launcher cache/backups from stage
foreach ($junk in @("launcher\cache", "launcher\backups", "launcher\__pycache__")) {
    $jp = Join-Path $stageDir $junk
    if (Test-Path $jp) { Remove-Item -Recurse -Force $jp }
}

Compress-Archive -Path (Join-Path $stageDir "*") -DestinationPath $zipPath -CompressionLevel Optimal
Remove-Item -Recurse -Force $stageDir

$fi = Get-Item $zipPath
Write-Host ("[OK] Release packaged: {0} ({1:N0} bytes)" -f $fi.FullName, $fi.Length)
