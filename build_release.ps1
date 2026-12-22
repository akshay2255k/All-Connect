$ErrorActionPreference = "Stop"

$Version = "1.2.5"
$Root = $PSScriptRoot
$ReleaseDir = Join-Path $Root "release\v$Version"
$PyInstaller = Join-Path $Root "pc_engine\venv\Scripts\pyinstaller.exe"
$SpecFile = Join-Path $Root "installer\AllConnectEngine.spec"
$EngineDistDir = Join-Path $Root "pc_engine_dist\AllConnectEngine"
$EngineExe = Join-Path $EngineDistDir "AllConnectEngine.exe"
$IssFile = Join-Path $Root "installer\AllConnect.iss"

New-Item -ItemType Directory -Force -Path $ReleaseDir | Out-Null

Write-Host "=== [1/4] Building Frozen PC Engine (PyInstaller onedir) ===" -ForegroundColor Cyan
if (-not (Test-Path $PyInstaller)) {
    throw "PyInstaller not found at $PyInstaller. Install it with: pc_engine\venv\Scripts\pip.exe install pyinstaller"
}
& $PyInstaller --noconfirm --clean --distpath (Join-Path $Root "pc_engine_dist") --workpath (Join-Path $Root "pc_engine_build") $SpecFile
if ($LASTEXITCODE -ne 0) { throw "PyInstaller build failed with exit code $LASTEXITCODE" }
if (-not (Test-Path $EngineExe)) { throw "Frozen binary missing at $EngineExe" }

# Copy cloudflared.exe alongside AllConnectEngine.exe if installed on the build machine
$cfSearch = @(
    "${env:ProgramFiles(x86)}\cloudflared\cloudflared.EXE",
    "${env:ProgramFiles(x86)}\cloudflared\cloudflared.exe",
    "${env:ProgramFiles}\cloudflared\cloudflared.exe",
    "$env:LOCALAPPDATA\Microsoft\WinGet\Links\cloudflared.exe"
)
$cmdCf = Get-Command cloudflared -ErrorAction SilentlyContinue
if ($cmdCf) { $cfSearch = @($cmdCf.Source) + $cfSearch }
$cfFound = $cfSearch | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if ($cfFound) {
    Copy-Item -Force $cfFound (Join-Path $EngineDistDir "cloudflared.exe")
    Write-Host "Bundled cloudflared.exe from $cfFound" -ForegroundColor DarkGray
}

Write-Host "=== Building Windows 11 Share Target Sparse MSIX ===" -ForegroundColor Cyan
$ShareBuildScript = Join-Path $Root "installer\share_target\build_share_target.ps1"
& $ShareBuildScript -Version $Version
if ($LASTEXITCODE -ne 0) { throw "Share Target MSIX build failed ($LASTEXITCODE)" }

$ShareOutDir = Join-Path $Root "installer\share_target\out"
Copy-Item -Force (Join-Path $ShareOutDir "AllConnectShareTarget.exe") (Join-Path $EngineDistDir "AllConnectShareTarget.exe")
Copy-Item -Force (Join-Path $ShareOutDir "AllConnectShareTarget.msix") (Join-Path $EngineDistDir "AllConnectShareTarget.msix")
Copy-Item -Force (Join-Path $ShareOutDir "AllConnectShareTarget.cer") (Join-Path $EngineDistDir "AllConnectShareTarget.cer")
New-Item -ItemType Directory -Force -Path (Join-Path $EngineDistDir "Assets") | Out-Null
Copy-Item -Force (Join-Path $ShareOutDir "Assets\*.png") (Join-Path $EngineDistDir "Assets")

Write-Host "=== Smoke-testing Frozen Engine (--mode system-setup --status) ===" -ForegroundColor Yellow
$statusOut = (& $EngineExe --mode system-setup --status | Out-String)
if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($statusOut)) {
    throw "Frozen engine smoke test failed (exit=$LASTEXITCODE)"
}
$null = ($statusOut | ConvertFrom-Json)
Write-Host "Frozen engine smoke test OK!" -ForegroundColor Green

Write-Host "=== [2/4] Building Windows App (Flutter Release) ===" -ForegroundColor Cyan
Push-Location (Join-Path $Root "windows_app")
try {
    flutter build windows --release
    if ($LASTEXITCODE -ne 0) { throw "Flutter Windows release build failed ($LASTEXITCODE)" }
} finally {
    Pop-Location
}

Write-Host "=== [3/4] Compiling Windows Setup Installer (Inno Setup 6) ===" -ForegroundColor Cyan
$isccCandidates = @(
    "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe",
    "${env:ProgramFiles}\Inno Setup 6\ISCC.exe",
    "$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe"
)
$Iscc = $isccCandidates | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $Iscc) {
    $cmdIscc = Get-Command ISCC.exe -ErrorAction SilentlyContinue
    if ($cmdIscc) { $Iscc = $cmdIscc.Source }
}
if (-not $Iscc) {
    throw "Inno Setup 6 (ISCC.exe) not found. Install JRSoftware.InnoSetup first."
}
& $Iscc $IssFile
if ($LASTEXITCODE -ne 0) { throw "Inno Setup compilation failed ($LASTEXITCODE)" }

Write-Host "=== [4/4] Building Signed Android Release APK ===" -ForegroundColor Cyan
Push-Location (Join-Path $Root "mobile_app")
try {
    flutter build apk --release
    if ($LASTEXITCODE -ne 0) { throw "Flutter Android APK release build failed ($LASTEXITCODE)" }
} finally {
    Pop-Location
}

$ApkSrc = Join-Path $Root "mobile_app\build\app\outputs\flutter-apk\app-release.apk"
$ApkDst = Join-Path $ReleaseDir "AllConnect_v$Version.apk"
$SetupExe = Join-Path $ReleaseDir "AllConnect_Setup_v$Version.exe"
if (-not (Test-Path $ApkSrc)) { throw "Built APK missing at $ApkSrc" }
Copy-Item -Force $ApkSrc $ApkDst

if (-not (Test-Path $SetupExe)) { throw "Built Setup EXE missing at $SetupExe" }

$SumsFile = Join-Path $ReleaseDir "SHA256SUMS.txt"
$Hashes = @()
foreach ($artifact in @($SetupExe, $ApkDst)) {
    $h = Get-FileHash -Algorithm SHA256 -Path $artifact
    $name = Split-Path -Leaf $artifact
    $Hashes += "$($h.Hash.ToLowerInvariant())  $name"
}
$Hashes | Set-Content -Encoding UTF8 $SumsFile

Write-Host ""
Write-Host "=== Release Build Complete ($ReleaseDir) ===" -ForegroundColor Green
Get-ChildItem $ReleaseDir | Select-Object Name, Length, LastWriteTime | Format-Table -AutoSize
Get-Content $SumsFile
