param(
    [string]$Version = "1.1.2"
)

$ErrorActionPreference = "Stop"

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$Root = (Resolve-Path (Join-Path $ScriptDir "..\..")).Path
$CppDir = Join-Path $Root "pc_engine\share_target_cpp"
$CppSrc = Join-Path $CppDir "share_target.cpp"
$OutDir = Join-Path $ScriptDir "out"
$AssetsOutDir = Join-Path $OutDir "Assets"
$StageDir = Join-Path $OutDir "msix_stage"

New-Item -ItemType Directory -Force -Path $OutDir, $AssetsOutDir, $StageDir | Out-Null

function Find-VsWhereVcvars64 {
    $candidates = @(
        "C:\Program Files\Microsoft Visual Studio\18\Insiders\VC\Auxiliary\Build\vcvars64.bat",
        "C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Auxiliary\Build\vcvars64.bat",
        "C:\Program Files\Microsoft Visual Studio\2022\Professional\VC\Auxiliary\Build\vcvars64.bat",
        "C:\Program Files\Microsoft Visual Studio\2022\Enterprise\VC\Auxiliary\Build\vcvars64.bat",
        "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat"
    )
    foreach ($c in $candidates) {
        if (Test-Path $c) { return $c }
    }
    $vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
    if (Test-Path $vswhere) {
        $installPath = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath 2>$null
        if ($installPath) {
            $vc = Join-Path $installPath "VC\Auxiliary\Build\vcvars64.bat"
            if (Test-Path $vc) { return $vc }
        }
    }
    throw "Visual Studio C++ x64 build tools (vcvars64.bat) not found."
}

function Find-WinSdkTool([string]$ToolName) {
    $kitRoot = "${env:ProgramFiles(x86)}\Windows Kits\10\bin"
    if (-not (Test-Path $kitRoot)) {
        throw "Windows 10/11 SDK bin directory not found."
    }
    $versions = Get-ChildItem -Path $kitRoot -Directory | Sort-Object Name -Descending
    foreach ($ver in $versions) {
        $candidate = Join-Path $ver.FullName "x64\$ToolName"
        if (Test-Path $candidate) { return $candidate }
    }
    throw "$ToolName not found in Windows SDK x64 bin."
}

$Vcvars64 = Find-VsWhereVcvars64
$MakeAppx = Find-WinSdkTool "makeappx.exe"
$SignTool = Find-WinSdkTool "signtool.exe"

Write-Host "[1/4] Compiling AllConnectShareTarget.exe with C++/WinRT..." -ForegroundColor Cyan
$ExeOut = Join-Path $OutDir "AllConnectShareTarget.exe"
$ExeCppCopy = Join-Path $CppDir "AllConnectShareTarget.exe"
$ObjOut = Join-Path $OutDir "share_target.obj"

$compileCmd = "`"$Vcvars64`" >nul && cl /nologo /EHsc /std:c++20 /O2 /DUNICODE /D_UNICODE /DWIN32_LEAN_AND_MEAN /Fo`"$ObjOut`" /Fe`"$ExeOut`" `"$CppSrc`" /link /SUBSYSTEM:WINDOWS ws2_32.lib windowsapp.lib shell32.lib user32.lib"
cmd.exe /c $compileCmd
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $ExeOut)) {
    throw "Failed to compile AllConnectShareTarget.exe (exit $LASTEXITCODE)"
}
Copy-Item -Path $ExeOut -Destination $ExeCppCopy -Force

Write-Host "[2/4] Generating Share Target PNG icon assets..." -ForegroundColor Cyan
$PythonExe = Join-Path $Root "pc_engine\venv\Scripts\python.exe"
if (-not (Test-Path $PythonExe)) {
    $PythonExe = "python"
}
$LogoSrc = Join-Path $Root "asset\logo.png"
if (-not (Test-Path $LogoSrc)) {
    $LogoSrc = Join-Path $Root "windows_app\windows\runner\resources\app_icon.ico"
}
& $PythonExe (Join-Path $ScriptDir "generate_assets.py") $LogoSrc $AssetsOutDir
if ($LASTEXITCODE -ne 0) {
    throw "Failed to generate Share Target PNG assets."
}

Write-Host "[3/4] Staging and packing Sparse MSIX package..." -ForegroundColor Cyan
if (Test-Path $StageDir) {
    Remove-Item -Path $StageDir -Recurse -Force
}
New-Item -ItemType Directory -Force -Path (Join-Path $StageDir "Assets") | Out-Null

$ManifestSrc = Join-Path $ScriptDir "AppxManifest.xml"
$ManifestDst = Join-Path $StageDir "AppxManifest.xml"
$verParts = ($Version -replace '[^0-9\.]', '').Split('.')
while ($verParts.Count -lt 4) { $verParts += "0" }
$AppxVersion = ($verParts[0..3] -join '.')
$manifestXml = (Get-Content -Raw -Path $ManifestSrc) -creplace '(\s)Version="[^"]+"', "`$1Version=`"$AppxVersion`""
[System.IO.File]::WriteAllText($ManifestDst, $manifestXml, (New-Object System.Text.UTF8Encoding($false)))

Copy-Item -Path (Join-Path $AssetsOutDir "*.png") -Destination (Join-Path $StageDir "Assets") -Force

$MsixOut = Join-Path $OutDir "AllConnectShareTarget.msix"
if (Test-Path $MsixOut) { Remove-Item -Path $MsixOut -Force }
& $MakeAppx pack /o /nv /d $StageDir /p $MsixOut
if ($LASTEXITCODE -ne 0 -or -not (Test-Path $MsixOut)) {
    throw "makeappx pack failed with exit code $LASTEXITCODE"
}

Write-Host "[4/4] Signing AllConnectShareTarget.exe and AllConnectShareTarget.msix..." -ForegroundColor Cyan
$PfxPath = if ($env:ALLCONNECT_SHARE_CERT_PFX) { $env:ALLCONNECT_SHARE_CERT_PFX } else { Join-Path $ScriptDir "AllConnectShareTarget.pfx" }
$PfxPassPlain = if ($env:ALLCONNECT_SHARE_CERT_PASS) { $env:ALLCONNECT_SHARE_CERT_PASS } else { "AllConnectShareDevCert!" }
$CerOut = Join-Path $OutDir "AllConnectShareTarget.cer"

if (-not (Test-Path $PfxPath)) {
    $rsa = [System.Security.Cryptography.RSA]::Create(2048)
    $dn = New-Object System.Security.Cryptography.X509Certificates.X500DistinguishedName("CN=Across")
    $req = New-Object System.Security.Cryptography.X509Certificates.CertificateRequest(
        $dn,
        $rsa,
        [System.Security.Cryptography.HashAlgorithmName]::SHA256,
        [System.Security.Cryptography.RSASignaturePadding]::Pkcs1
    )
    $req.CertificateExtensions.Add(
        (New-Object System.Security.Cryptography.X509Certificates.X509BasicConstraintsExtension($false, $false, 0, $false))
    )
    $req.CertificateExtensions.Add(
        (New-Object System.Security.Cryptography.X509Certificates.X509KeyUsageExtension(
            [System.Security.Cryptography.X509Certificates.X509KeyUsageFlags]::DigitalSignature,
            $true
        ))
    )
    $eku = New-Object System.Security.Cryptography.OidCollection
    $eku.Add((New-Object System.Security.Cryptography.Oid("1.3.6.1.5.5.7.3.3"))) | Out-Null
    $req.CertificateExtensions.Add(
        (New-Object System.Security.Cryptography.X509Certificates.X509EnhancedKeyUsageExtension($eku, $false))
    )
    $notBefore = [System.DateTimeOffset]::UtcNow.AddMinutes(-5)
    $notAfter = $notBefore.AddYears(10)
    $cert = $req.CreateSelfSigned($notBefore, $notAfter)
    $cert.FriendlyName = "All Connect Share Target Code Signing"
    $pfxBytes = $cert.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Pfx, $PfxPassPlain)
    [System.IO.File]::WriteAllBytes($PfxPath, $pfxBytes)
    [System.IO.File]::WriteAllBytes($CerOut, $cert.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Cert))
    $cert.Dispose()
    $rsa.Dispose()
} else {
    $loadedCert = New-Object System.Security.Cryptography.X509Certificates.X509Certificate2($PfxPath, $PfxPassPlain)
    [System.IO.File]::WriteAllBytes($CerOut, $loadedCert.Export([System.Security.Cryptography.X509Certificates.X509ContentType]::Cert))
    $loadedCert.Dispose()
}

& $SignTool sign /fd SHA256 /f $PfxPath /p $PfxPassPlain $ExeOut
if ($LASTEXITCODE -ne 0) { throw "signtool failed on AllConnectShareTarget.exe" }
Copy-Item -Path $ExeOut -Destination $ExeCppCopy -Force

& $SignTool sign /fd SHA256 /f $PfxPath /p $PfxPassPlain $MsixOut
if ($LASTEXITCODE -ne 0) { throw "signtool failed on AllConnectShareTarget.msix" }

Write-Host "Share Target built and signed successfully in: $OutDir" -ForegroundColor Green
